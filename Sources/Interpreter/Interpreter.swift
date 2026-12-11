enum InterpreterFault: Error { case invalidProgram }

struct GuestThrow: Error { let value: Value }

enum Operand {
    case objectPattern(ObjectPatternSource)
    // Only property references carry source slices for diagnostics.
    indirect case privateMember(Value, PrivateName, Slice<Units>?), property(Value, Value, Slice<Units>?)
    case superMember(Value, Value), arguments([Value]), value(Value)
    case name(String, ScopeHandle?, GlobalName? = nil), objectBinding(Value, String)
    case callee(Value, Value, directEval: Bool), iterator(Iteration)
}

struct Scope {
    let parent: ScopeHandle?
    var deletable: Set<Units> = []
    var catchName: Units?
    var argumentsBeforeDestructuring: Value?
    var shapeWatch: MutationWatch?
    var layoutWatch: MutationWatch?
    var imports: [Units: ModuleBinding] = [:] { didSet { shapeWatch?.invalidate(); layoutWatch?.invalidate() } }
    var withBase: Value? { didSet { shapeWatch?.invalidate(); layoutWatch?.invalidate() } }
    var hasWith = false
    var privateNames: [Units:PrivateKind] = [:]
    var dynamicBindings = false
    var kinds: [Units: BindingKind] = [:] { didSet { dynamicBindings = true; shapeWatch?.invalidate(); layoutWatch?.invalidate() } }
    var values = ScopeValues()
}

struct CallbackWatermark {
    let objects: Int
    let symbols: Int
    let scopes: Int
}

private enum Completion {
    case normal(Value, next: Int), returned(Value), thrown(Value)
    case jump(Int, environment: ScopeHandle, handlers: Int, value: Value)
}

private struct Handler {
    enum Action { case closeIterator(Iteration), capture(Int?), cleanup(Int?), resume(Completion) }
    let action: Action
    let environment: ScopeHandle
    let height: Int
    var resources: DisposalResources?
}

private struct Frame {
    var realm = 0
    let executable: ExecutableProgram
    var program: Program { _read { yield executable.contents } }
    var environment: ScopeHandle
    let receiver: Value
    var binding: CallBinding?
    var calleeID: Int?
    var nativeCaller: Value?
    var variableEnvironment = ScopeHandle.global
    var annexCopies: Set<Int> = []
    var initializingParameters: ScopeHandle?
    var constructed: Value?
    var asyncPromise: Int?
    var pendingRegisterCall = false
    var registerCaller: RegisterFunction.Suspension?
    var registerResumePC = -1
    var parameterArguments: [Value] = []
    var pendingRest = false
    var callbackPostlude = 0
    var generatorID: Int?
    var delegate: Iteration?
    var delegateInput: (String, Value)?
    var delegateMethod = "next"
    var forwardingYield = false
    var pc = 0
    var completion = Value.undefined
    var stack: [Operand] = []
    var handlers: [Handler] = []
    var strict: Bool { program.strict || program.strictRegions.contains { $0.contains(pc - 1) } }
}

private extension HeapTrace {
    func frame(_ f: Frame) {
        realm(f.realm)
        f.registerCaller?.visitLiveOperands(beforeCall:f.pendingRegisterCall) { value($0) }
        self.scope(f.environment); self.scope(f.variableEnvironment)
        self.value(f.nativeCaller); self.value(f.receiver); self.binding(f.binding); self.object(f.calleeID)
        self.value(f.constructed); self.object(f.asyncPromise); self.object(f.generatorID)
        f.parameterArguments.forEach(self.value)
        self.iterator(f.delegate); self.value(f.delegateInput?.1); self.value(f.completion)
        for h in f.handlers {
            self.scope(h.environment); self.disposalResources(h.resources)
            switch h.action {
            case .closeIterator(let it): self.iterator(it)
            case .resume(let completion):
                switch completion {
                case .normal(let v,_), .returned(let v), .thrown(let v): self.value(v)
                case .jump(_,let env,_,let v): self.scope(env); self.value(v)
                }
            default: break
            }
        }
        for operand in f.stack {
            switch operand {
            case .objectPattern(let p): self.value(p.value); p.excluded.forEach(self.key)
            case .privateMember(let base,let key,_): self.value(base); self.scope(key.environment)
            case .superMember(let base,let key): self.value(base); self.value(key)
            case .arguments(let args): args.forEach(self.value)
            case .value(let v), .objectBinding(let v,_): self.value(v)
            case .name(_,let env,_): self.scope(env)
            case .property(let base,let key,_), .callee(let base,let key,_): self.value(base); self.value(key)
            case .iterator(let it): self.iterator(it)
            }
        }
    }
}

let errorClasses: Set<String> = [
    "Error", "AggregateError", "TypeError", "ReferenceError", "RangeError", "SyntaxError", "URIError", "EvalError",
]

private let otherGlobals: Set<String> = [
    "console", "print",
]

public let maximumScriptBytes = 512 * 1024
public let maximumShellScriptBytes = 8 * 1024 * 1024

/// A family of scripts sharing their global environment, heap, and intrinsic objects.
public final class JavaScriptRealm {
    let heap = HeapStorage()
    package func configureShellCollection(_ options: ShellCollectionOptions) {
        heap.collectionOptions = options
        shellFeatures.collection = options
    }
    let scopes = ScopeStorage()
    var keptObjects: Set<Int> = []
    private var keptSymbols: Set<JSSymbol> = []

    func keepDuringJob(_ value: Value) {
        if case .object(let id) = value { keptObjects.insert(id) }
        else if case .symbol(let s) = value { keptSymbols.insert(s) }
    }

    func clearKeptObjects() {
        keptObjects.removeAll(keepingCapacity:true)
        keptSymbols.removeAll(keepingCapacity:true)
    }
    var cleanupTasks: [Int] = []
    var runningCleanup = false
    private(set) var lastException: Value?
    var resolveModuleURL: ((String, String) throws -> String)?
    var moduleDisplayName: ((String) -> String)?
    var preparedBrowserModules: [ModuleID: (program: Program, json: Value?)] = [:]
    var readModuleSource: ((ModuleID) throws -> String)?
    var reportModuleRejection: ((String) -> Void)?
    var moduleResponseURL: ((String) -> String)?
    var fetchImportedModule: ((ModuleID, String, @escaping (String?) -> Void) -> Void)?
    var pendingBrowserImports: Set<Int> = []
    var browserModuleExceptions: [ModuleID: (name: String, value: Value)] = [:]
    #if os(macOS)
    weak var browser: WebKitDocumentRealm?
    #endif
    var jobs: [QueuedPromiseJob?] = []
    var jobsRunThisCheckpoint = 0
    var jobCursor = 0
    var pendingRejections: [Int] = []
    var jobDrainDepth = 0
    package var agentWaitMilliseconds: UInt64 = 10_000
    var agentHost: (any RealmAgentHost)?
    var shellTimers: [ShellTimer] = []
    var sharedWaiters: [(promise: Int, ticket: any SharedWait)] = []
    var atomicWaiters: [AtomicWaiter] = []
    var atomicTasks: [(Int,Value)] = []
    var allocatedBufferBytes = 0
    var nextBufferCollection = 8 * 1_048_576
    var nextSymbolID = 0
    var activeRealm = 0
    var shellPreferredLocale: LocaleIdentifier?
    var allowGlobalConstRedeclaration = false
    var allowInteractiveLexicalRedeclaration = false
    var realmRecords = RealmStore()
    private let nativeProgram = ExecutableProgram()
    private var frame = Frame(executable: ExecutableProgram(), environment: .global, receiver: .undefined)
    private var callers: [Frame] = []
    private var resumedPromise: PromiseRecord?
    private var activeNative: Value?
    private var checkpointStack: [String] = []
    private var suspendedModuleCallers: [([Frame], Frame)] = []
    private var suspendedCallStacks: [([Frame], Frame)] = []
    private var asyncGenerators: [Int: AsyncGenerator] = [:]
    private var generators: [Int: GeneratorState] = [:]

    var spinLoad: (address: ObjectIdentifier, offset: Int, bits: UInt64, count: Int)?
    var dateOffsets = DateHost.OffsetCache()
    var calendarYearMonths: (name:String, year:Int, months:[RegionalCalendar.Month])?
    var scalarResults = ScalarResultCache()
    var registerBank = RegisterBank()
    var registerParents: [RegisterFunction.ReturnSite] = []
    // Numeric leaf calls execute to completion without invoking guest code.
    var numericRegisters: [Double] = []
    private var blockRegisters: [Double] = []
    private var shellDeadline: UInt64?
    private(set) var shellFeatures = ShellFeatures()
    var lastNumericString: (units:Units, number:Double)?
    var shellCanBlock = true
    var browserTerminationRequested: (() -> Bool)?
    var browserCanCompile: ((String) -> Bool)?
    var allowsStringCompilation = true
    var documentTitle: (read: () -> String, write: (String) -> Void)?
    var shellQuit: (() -> Never)?
    var failNextCode = false
    var shellOutput: ((String) -> Void)?
    private var readShellBytes: ((String, String?) throws -> [UInt8])?
    package private(set) var shellAsyncExpected: UInt32 = 0
    package private(set) var shellAsyncPassed: UInt32 = 0
    private var readShellScript: ((String, String?) throws -> (origin: String, source: String))?
    var scriptByteLimit = maximumScriptBytes
    var stringUnitLimit: Int { shellOutput == nil ? 4_194_304 : 32 * 1_048_576 }
    var hasParserStackSpace: (() -> Bool)?
    var parserNestingLimit = 16
    var callbackNestingLimit = 32
    var wasmFeatures = WasmFeatures()
    var wasmMemoryBufferAPIs = true
    package func setShellWasmOption(_ key: String, enabled: Bool) -> Bool {
        switch key {
        case "--useWasmSIMD": wasmFeatures.simd = enabled
        case "--useWasmRelaxedSIMD": wasmFeatures.relaxedSIMD = enabled
        case "--useWasmTailCalls": wasmFeatures.tailCalls = enabled
        case "--useWasmMultiMemory": wasmFeatures.multiMemory = enabled
        case "--useWasmWideArithmetic": wasmFeatures.wideArithmetic = enabled
        case "--useWasmMemoryToBufferAPIs":
            wasmMemoryBufferAPIs = enabled
            if let proto = prototypes["WebAssembly.Memory"] {
                for method in ["toFixedLengthBuffer","toResizableBuffer"] {
                    if enabled { heap[proto].hidden(method,builtin("WebAssembly.Memory.prototype."+method)) }
                    else { heap[proto].remove(Units(method.utf16)) }
                }
            }
        case "--useWasm":
            if enabled && !webAssemblyEnabled { installWebAssembly() }
            if !enabled { heap[global].remove(Units("WebAssembly".utf16)) }
            webAssemblyEnabled = enabled
        default: return false
        }
        return true
    }
    var webAssemblyEnabled: Bool
    var wasmCompilationPolicy: (() -> String?)?
    func checkWasmCompilationPolicy() throws {
        if let message = wasmCompilationPolicy?() {
            throw GuestThrow(value:newError("WebAssembly.CompileError",message:Units(message.utf16)))
        }
    }
    func shellPrintCompletesAsyncTest(_ value: Value?) -> Bool {
        guard shellAsyncExpected != 0, value?.same(.string(Units("Test262:AsyncTestComplete".utf16))) == true else { return false }
        shellAsyncPassed &+= 1
        return true
    }
    public init(webAssembly: Bool = true) {
        webAssemblyEnabled = webAssembly
        installIntrinsics()
    }

    public func installTestShell(arguments: [String], compact: Bool = false, canBlock: Bool = true,
                                 watchdogMilliseconds: UInt32 = 10_000, bigIntMath: Bool = false, dollarVM: Bool = false, temporal: Bool = false, resources: Bool = false, shadowRealm: Bool = false, promiseIsPromise: Bool = false, currencyChoices: Bool = false, deferredImports: Bool = false, iteratorMethods: IteratorProposalMethods = [], asyncStackTrace: Bool = true,
                                 onQuit: (() -> Never)? = nil,
                                 readBytes: ((String, String?) throws -> [UInt8])? = nil,
                                 readScript: ((String, String?) throws -> (origin: String, source: String))? = nil,
                                 output: @escaping (String) -> Void) {
        shellOutput = output
        setTag(global,"global")
        heap[global].hidden("console",.undefined)
        heap[global].hidden("createNoopNativeFunctionWithCapture", builtin("TestShell.createNoopNativeFunctionWithCapture"))
        shellFeatures = ShellFeatures(watchdogMilliseconds:watchdogMilliseconds, bigIntMath:bigIntMath, dollarVM:dollarVM, temporal:temporal, resources:resources, shadowRealm:shadowRealm, promiseIsPromise:promiseIsPromise, currencyChoices:currencyChoices, deferredImports:deferredImports, iteratorMethods:iteratorMethods, asyncStackTrace:asyncStackTrace)
        shellFeatures.wasm = wasmFeatures
        shellFeatures.collection = heap.collectionOptions
        shellFeatures.wasmEnabled = webAssemblyEnabled
        shellFeatures.wasmMemoryBufferAPIs = wasmMemoryBufferAPIs
        if promiseIsPromise, let id = objectID(builtin("Promise")) { heap[id].hidden("isPromise", builtin("Promise.isPromise")) }
        installIteratorProposals(iteratorMethods)
        if bigIntMath { installBigIntMath() }
        if dollarVM { installDollarVM() }
        if temporal { installTemporal() }
        if resources { installDisposal() }
        if shadowRealm { installShadowRealm() }
        shellCanBlock = canBlock
        // Both conformance shells enforce the time watchdog. Library callers
        // without a watchdog use the deterministic instruction budget.
        scriptByteLimit = maximumShellScriptBytes
        instructionBudget = Int.max
        // The full shell runs programs that retain large graphs, such as
        // syntax trees. Every mode still collects before enforcing its limit.
        shellFeatures.compact = compact
        heap.maximumLiveObjects = compact ? HeapStorage.defaultObjectLimit : HeapStorage.fullShellObjectLimit
        scopes.compact = compact
        shellQuit = onQuit
        if onQuit != nil { heap[global].hidden("quit",builtin("TestShell.quit")) }
        readShellBytes = readBytes
        if readBytes != nil {
            heap[global].hidden("read", builtin("TestShell.read"))
            heap[global].hidden("readFile", builtin("TestShell.readFile"))
        }
        heap[global].hidden("wasmTestLoopCount", .number(100))
        heap[global].hidden("asyncTestStart",builtin("TestShell.asyncTestStart"))
        heap[global].hidden("asyncTestPassed",builtin("TestShell.asyncTestPassed"))
        readShellScript = readScript
        if readScript != nil { heap[global].hidden("load", builtin("TestShell.load")) }
        heap[global].hidden("print", builtin("print"))
        heap[global].hidden("testLoopCount", .number(100))
        for name in ["atob", "btoa", "setRandomSeed", "getRandomSeed", "setUnhandledRejectionCallback", "createGlobalObject", "runString", "transferArrayBuffer", "noInline", "neverInlineFunction", "noDFG", "noFTL", "optimizeNextInvocation",
                     "fiatInt52", "ensureArrayStorage", "effectful42", "createHeapBigInt", "createNonRopeNonAtomString", "preciseTime", "reoptimizationRetryCount",
                     "checkModuleSyntax", "checkScriptSyntax", "numberOfDFGCompiles", "isFinalTier", "OSRExit", "noOSRExitFuzzing", "version", "drainMicrotasks", "loadString", "gc", "edenGC", "fullGC", "releaseWeakRefs", "finalizationRegistryLiveCount", "finalizationRegistryDeadCount", "failNextNewCodeBlock"] {
            heap[global].hidden(name, builtin("TestShell." + name))
        }
        if !arguments.isEmpty {
            let args = makeArray(arguments.map { .string(Units($0.utf16)) })
            heap[global].hidden("arguments", args)
        }
        var host = HeapObject(prototype: prototypes["Object"])
        host.hidden("detachArrayBuffer", builtin("$262.detachArrayBuffer"))
        host.hidden("IsHTMLDDA",makeMasquerader())
        heap[global].hidden("makeMasquerader",builtin("TestShell.makeMasquerader"))
        host.hidden("createRealm",builtin("$262.createRealm"))
        host.hidden("globalObjectFor",builtin("$262.globalObjectFor"))
        host.hidden("gc",builtin("TestShell.gc"))
        host.hidden("global", .object(global))
        host.hidden("evalScript", builtin("$262.evalScript"))
        if agentHost == nil { agentHost = makeAgentHost() }
        if agentHost != nil {
            var agent = HeapObject(prototype:prototypes["Object"])
            for name in ["start","receiveBroadcast","report","sleep","broadcast","getReport","leaving","monotonicNow"] {
                agent.hidden(name,builtin("Agent." + name))
            }
            host.hidden("agent",allocate(agent))
            heap[global].hidden("setTimeout",builtin("TestShell.setTimeout"))
            heap[global].hidden("waitForReport",builtin("TestShell.waitForReport"))
            heap[global].hidden("waiterListSize",builtin("TestShell.waiterListSize"))
        }
        let helper = allocate(host)
        heap[global].hidden("$262", helper)
        heap[global].hidden("$", helper)
    }

    func createBuiltinGlobal(prototype: Value, shadow: Bool = false) throws -> Value {
        let proto = objectID(prototype)
        let child = createRealmRecord()
        realmRecords[child].collectibleShellGlobal = !shadow
        let parent = activeRealm
        activeRealm = child
        defer { activeRealm = parent }
        installIntrinsics()
        if let proto { heap[global].prototype = proto }
        if shellFeatures.bigIntMath { installBigIntMath() }
        if shellFeatures.dollarVM { installDollarVM() }
        if shadow { installShadowConsole() }
        if shellFeatures.temporal { installTemporal() }
        if shellFeatures.resources { installDisposal() }
        if shellFeatures.shadowRealm { installShadowRealm() }
        return .object(global)
    }

    private func createRealmRecord() -> Int {
        let child = realmRecords.nextID
        realmRecords.append(RealmRecord(id:child, global:heap.count + 1, scope:scopes.allocate(Scope(parent:nil))))
        return child
    }

    func createShellRealm() throws -> Value {
        guard let output = shellOutput else { throw InterpreterFault.invalidProgram }
        let parent = activeRealm, child = createRealmRecord()
        activeRealm = child
        defer { activeRealm = parent }
        installIntrinsics()
        installTestShell(arguments:[],compact:scopes.compact,canBlock:shellCanBlock,watchdogMilliseconds:shellFeatures.watchdogMilliseconds, bigIntMath:shellFeatures.bigIntMath, dollarVM:shellFeatures.dollarVM, temporal:shellFeatures.temporal, resources:shellFeatures.resources, shadowRealm:shellFeatures.shadowRealm, promiseIsPromise:shellFeatures.promiseIsPromise, currencyChoices:shellFeatures.currencyChoices, deferredImports:shellFeatures.deferredImports, iteratorMethods:shellFeatures.iteratorMethods, asyncStackTrace:shellFeatures.asyncStackTrace, onQuit:shellQuit,readBytes:readShellBytes,readScript:readShellScript,output:output)
        return try property(.object(global),Units("$262".utf16))
    }

    func allocate(_ object: HeapObject) -> Value {
        let id = heap.count
        appendObject(object)
        return .object(id)
    }

    private func scope(_ parent: ScopeHandle, _ kinds: [Units: BindingKind] = [:]) -> ScopeHandle {
        scopes.allocate(Scope(parent:parent,hasWith:scopes[parent].hasWith,kinds:kinds))
    }

    private func owner(_ name: String) -> ScopeHandle? {
        var id: ScopeHandle? = frame.environment
        while let index = id {
            if scopes[index].kinds[name] != nil { return index }
            id = scopes[index].parent
        }
        return nil
    }

    var proxyDepth = 0
    private func identifierReference(_ name: String) throws -> Operand {
        try identifierReference(name, key: Units(name.utf16), startingAt: frame.environment)
    }

    private func identifierReference(_ name: String, key: Units, startingAt start: ScopeHandle?) throws -> Operand {
        var env = start
        while let i = env {
            if scopes[i].kinds[key] != nil { return .name(name, i) }
            if let base = scopes[i].withBase, try hasProperty(base, key) {
                let blocked = try property(base, .symbol(.wellKnown("unscopables")))
                if try objectID(blocked) == nil || !property(blocked, key).booleanValue(in:self) {
                    return .objectBinding(base, name)
                }
            }
            env = scopes[i].parent
        }
        let globalOwner: ScopeHandle? = try hasProperty(.object(global), key) ? rootScope : nil
        return .name(name, globalOwner)
    }

    private var intrinsicNames: [Int: Value] = [:]
    func objectValue(_ id: Int) -> Value { intrinsicNames[id] ?? .object(id) }

    func objectID(_ value: Value) -> Int? {
        if case .object(let id) = value { return id }
        guard case .constructor(let name,let ownerRealm) = value else { return nil }
        let context = realmRecords[ownerRealm]
        if let id = context.intrinsics[name] { return id }
        let parent = name != "Error" && (errorClasses.contains(name) || wasmErrors.contains(name) || name == "SuppressedError") ? objectID(.constructor("Error",ownerRealm)) : context.prototypes["Function"]
        var obj = HeapObject(prototype: parent)
        obj.hidden("length", .number(Double(intrinsicArity(name))))
        let display = name.firstIndex(of: "[").map { String(name[$0...]) } ??
            name.split(separator: ".").last.map(String.init) ?? name
        obj.hidden("name", .string(Units((name.hasPrefix("get ") ? name : name.contains(".get [") ? "get " + display : display).utf16)))
        obj.readOnly = [.string(Units("length".utf16)), .string(Units("name".utf16))]
        if name == "%ThrowTypeError%" {
            obj.hidden("name", .string([]))
            obj.permanent.formUnion(obj.keys)
            obj.extensible = false
        }
        if let id = context.prototypes[name] {
            obj.hidden("prototype", .object(id))
            obj.readOnly.insert(Units("prototype".utf16))
            obj.permanent.insert(Units("prototype".utf16))
        }
        if name == "Error" { obj.set(Units("stackTraceLimit".utf16), .number(100)) }
        if let members = context.members[name] {
            for key in members.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
                guard let member = members[key] else { continue }
                obj.set(key, member)
                obj.nonEnumerable.insert(key)
                if case .number = member { obj.readOnly.insert(key); obj.permanent.insert(key) }
            }
        }
        let id = heap.count
        obj.realmID = ownerRealm
        heap.append(obj)
        context.intrinsics[name] = id
        intrinsicNames[id] = value
        return id
    }

    func prototype(of value: Value) -> Int? {
        switch value {
        case .object(let id): return heap[id].prototype
        case .constructor: return objectID(value).flatMap { heap[$0].prototype }
        case .string: return prototypes["String"]
        case .bool: return prototypes["Boolean"]
        case .number: return prototypes["Number"]
        case .symbol: return prototypes["Symbol"]
        case .bigint: return prototypes["BigInt"]
        case .null, .undefined: return nil
        }
    }

    // This lookup is used only to prove that an optimization cannot invoke
    // guest code. Accessors, proxies and exotic objects use the ordinary path.
    func directDataProperty(_ id: Int, _ key: Units) -> Value? {
        var owner: Int? = id
        while let current = owner {
            switch heap.ordinaryDataLookup(current, .string(key)) {
            case .value(let value): return value
            case .parent(let next): owner = next
            case .exotic: return nil
            }
        }
        return nil
    }

    // Only a warmed, same-realm getter made entirely of ordinary reads and
    // a primitive comparison can complete this guard without a guest frame.
    private func comparisonGetter(_ receiver: Int, getter: Value) -> Bool? {
        func data(_ id: Int, _ site: HeapStorage.MemberSite) -> Value? {
            switch heap.member(id,at:site,realm:activeRealm) {
            case .value(let value): return value
            case nil: return directDataProperty(id,site.key)
            default: return nil
            }
        }
        guard case .object(let id) = getter, let fn = heap.directClosure(id,realm:activeRealm), fn.function.preparation.called, !fn.function.arrow,
           let comparison = fn.function.body.receiverComparison,
           let lhs = data(receiver,comparison.field),
           case .object(let owner) = scopes.read(comparison.binding,from:fn.environment,in:self),
           let rhs = data(owner,comparison.property) else { return nil }
        switch (lhs,rhs) {
        case (.symbol,.symbol), (.string,.string), (.number,.number), (.bool,.bool),
             (.null,.null), (.undefined,.undefined), (.bigint,.bigint):
            return lhs.same(rhs) != comparison.negated
        default: return nil
        }
    }

    func newRegisterClosure(_ code: FunctionCode, in environment: ScopeHandle) -> Value? {
        guard frame.environment == environment, frame.variableEnvironment == environment,
              frame.realm == activeRealm, !collectionDueAtDispatch,
              heap.liveCount < heap.maximumLiveObjects else { return nil }
        // Use the ordinary allocation path for identity, descriptors, lexical
        // this, and GC accounting. No user code is called by this operation.
        return function(code,namedExpression:true)
    }

    var canEnterRegisterGetter: Bool {
        callers.count < 1008 && reentries < callbackNestingLimit-6 && scopes.count < 249_984 &&
            heap.liveCount < heap.maximumLiveObjects && !collectionDueAtDispatch
    }

    // A forwarding call has its own bytecode and never enters another fast
    // path. A numeric specialization of the same function may reject these
    // arguments, but that does not prevent borrowing a callback parameter.
    func relayCallee(_ target: Value) -> Closure? {
        guard case .object(let id) = target, canEnterRegisterGetter,
              let fn = heap.directClosure(id,realm:activeRealm), fn.function.preparation.called else { return nil }
        return fn
    }

    // A fresh synchronous generator delegated immediately via yield* cannot
    // escape when both iterator operations are the original intrinsics and
    // the body has no suspension point. Never invoke a user getter to check.
    func immediateDelegate(_ target: Value) -> Closure? {
        guard case .object(let id) = target, canEnterRegisterGetter,
              let fn = heap.directClosure(id,realm:activeRealm), fn.function.generator,
              !fn.function.asynchronous, fn.function.preparation.called else { return nil }
        let prep = fn.function.preparation
        prep.prepareDelegate(fn.function)
        guard prep.delegatedBody != nil,
              case .value(.object(let proto)) = heap.ordinaryDataLookup(id,.string(Units("prototype".utf16))),
              let generator = prototypes["%GeneratorPrototype%"], let iterator = prototypes["%IteratorPrototype%"],
              case .parent(generator) = heap.ordinaryDataLookup(proto,.string(Units("next".utf16))),
              case .parent(generator) = heap.ordinaryDataLookup(proto,.symbol(.wellKnown("iterator"))),
              case .value(let next) = heap.ordinaryDataLookup(generator,.string(Units("next".utf16))),
              next.same(builtin("Generator.prototype.next")),
              case .parent(iterator) = heap.ordinaryDataLookup(generator,.symbol(.wellKnown("iterator"))),
              case .value(let method) = heap.ordinaryDataLookup(iterator,.symbol(.wellKnown("iterator"))),
              method.same(builtin("Iterator.prototype.[Symbol.iterator]")) else { return nil }
        return fn
    }

    func registerCallee(_ target: Value, caller: RegisterFunction? = nil) -> Closure? {
        guard case .object(let id) = target, canEnterRegisterGetter,
              let fn = heap.directClosure(id,realm:activeRealm), fn.function.preparation.called else { return nil }
        // A partial scalar plan can handle some exits of a recursive function
        // while rejecting its recursive branch. The active register program
        // already has that branch, including the ordinary VM exit metadata.
        let prep = fn.function.preparation
        if prep.linkedRegisterEntry { return fn }
        if let caller, prep.registerFunction === caller { return fn }
        // A scalar plan is an alternative entry for ordinary VM calls.
        // Strict nested calls can share the same windows as their caller.
        guard fn.function.body.scalarFunction == nil || (caller != nil && fn.function.body.strict),
              fn.function.body.numericObjectFunction == nil, fn.function.body.localDateFunction == nil,
              fn.function.body.capturedNumberFunction == nil else { return nil }
        // Callback wrappers with rest parameters can complete without a
        // child register program. Their ordinary bytecode remains available
        // when the proven early return cannot be taken.
        if fn.function.body.callbackPredicate != nil { return fn }
        prep.prepareRegisters(fn.function)
        guard let program = prep.registerFunction else { return nil }
        if program.startsWithCapture {
            guard caller != nil && (prep.inlineCallback != nil || program.startsWithMap) else { return nil }
        } else if fn.function.body.scalarFunction == nil {
            prep.linkedRegisterEntry = true
        }
        return fn
    }

    func uncachedRegisterMember(_ receiver: Int, key: Units) -> HeapStorage.Member? {
        let key = PropertyKey.string(key)
        var cursor: Int? = receiver
        while let id = cursor {
            switch heap.ordinaryDataLookup(id,key) {
            case .value(let value): return .value(value)
            case .parent(let parent): cursor = parent
            case .exotic:
                return heap.read(id) { obj in
                    guard obj.proxy == nil, obj.view == nil, obj.argumentMap == nil,
                          obj.moduleBindings == nil, obj.deferredModule == nil, obj.virtualGetter == nil,
                          obj.indexedHost == nil, obj.classDefinition?.pendingComputedName == nil,
                          let accessor = obj.accessors[key], !accessor.isHostValue, obj.values[key] != nil else { return nil }
                    return .getter(accessor.getter)
                }
            }
        }
        // Every link was ordinary, including the last one. Distinguish a
        // proven miss from an exotic lookup that needs the general VM.
        return .value(.undefined)
    }

    func observeClassName(_ id: Int, _ key: PropertyKey) {
        if let cls = heap.read(id,{ $0.classDefinition }), cls.pendingComputedName != nil, key == .string([110,97,109,101]) {
            cls.pendingComputedName = nil
        }
    }

    // Ordinary dispatch also benefits from layout guards. A miss stays at
    // the original instruction, with the original receiver and source span.
    private func readMember(_ base: Value, key: Units, pc: Int) throws -> Value {
        guard case .object(let id) = base else { return try property(base,key) }
        let site = frame.executable.memberSite(at:pc,key:key)
        switch heap.member(id,at:site,realm:activeRealm) {
        case .value(let value): return value
        case .receiverField(let value):
            if canEnterRegisterGetter, min(instructionBudget,nextPoll) - steps > 3 {
                steps += 3
                return value
            }
        case .getter(let getter):
            let budget = min(instructionBudget,nextPoll) - steps
            if canEnterRegisterGetter, budget > 3,
               case .object(let target) = getter,
               let fn = heap.directClosure(target,realm:activeRealm),
               fn.function.preparation.called, !fn.function.arrow {
                if let key = fn.function.body.returnedReceiverField, let value = directDataProperty(id,key) {
                    heap.linkGetter(getter,field:key,at:site,realm:activeRealm)
                    steps += 3
                    return value
                }
                if budget > 6, let result = comparisonGetter(id,getter:getter) {
                    steps += 6
                    return .bool(result)
                }
            }
            return try readAccessor(getter,receiver:base)
        case nil: break
        }
        return try property(base,key)
    }

    func readAccessor(_ getter: Value, receiver: Value) throws -> Value {
        if case .undefined = getter { return .undefined }

        // A prepared synchronous getter that only returns this.field can skip
        // its callback frame when every property lookup is an ordinary data read.
        if case .object(let id) = getter, case .object(let base) = receiver,
           reentries < callbackNestingLimit, callers.count < 1018,
           !collectionDueAtDispatch, scopes.count < 249_998,
           heap.liveCount < heap.maximumLiveObjects, min(instructionBudget,nextPoll) - steps > 3,
           let function = heap.read(id, { object -> FunctionCode? in
               guard object.realmID == activeRealm, object.classDefinition == nil, object.proxy == nil,
                     object.nativeClosure == nil, object.bound == nil, !object.masqueradesAsUndefined else { return nil }
               return object.closure?.function
           }), function.preparation.called,
           !function.arrow, let key = function.body.returnedReceiverField,
           let value = directDataProperty(base,key) {
            steps += 3
            return value
        }
        if case .constructor(let name, _) = getter, case .object(let id) = receiver,
           let view = heap[id].view, view.kind != nil {
            switch name {
            case "TypedArray.prototype.get length": return .number(Double(view.length))
            case "TypedArray.prototype.get byteLength": return .number(Double(view.byteCount ?? 0))
            case "TypedArray.prototype.get byteOffset": return .number(Double(view.byteCount == nil ? 0 : view.offset))
            case "TypedArray.prototype.get buffer": return .object(view.buffer)
            default: break
            }
        }
        return try invokeCallback(getter, receiver: receiver, arguments: [])
    }

    func property(_ base: Value, _ key: Units, receiver: Value? = nil) throws -> Value {
        try property(base, .string(key), receiver: receiver)
    }

    func property(_ base: Value, _ key: PropertyKey, receiver: Value? = nil, bindingName: String? = nil) throws -> Value {
        let nextOwner: Int?
        switch base {
        case .undefined, .null: throw Problem.js("TypeError")
        case .object(let id):
            switch heap.ordinaryDataLookup(id, key) {
            case .value(let value): return value
            case .parent(let parent):
                return try inheritedProperty(parent, key, receiver: receiver ?? base, bindingName: bindingName)
            case .exotic: break
            }
            if let proxy = heap[id].proxy { return try proxyOperation(proxy, "get", [key.value, receiver ?? base]) }
            nextOwner = heap[id].prototype
            observeClassName(id,key)
            if let entry = heap[id].virtualGetter, entry.key == key { return try readAccessor(entry.getter, receiver:receiver ?? base) }
            if let host = heap[id].indexedHost, let index = arrayIndex(key), let value = host.item(index) { return value }
            if let v = heap[id].view, v.kind != nil, let i = numericIndex(key) { return v.get(i) }
            if heap[id].deferredModule != nil { try ensureDeferredEvaluation(id, key: key) }
            if case .string(let k) = key, let b = heap[id].moduleBindings?[k] { return try moduleValue(b) }
            if let value = heap[id].values[key] {
                if let accessor = heap[id].accessors[key] {
                    return try readAccessor(accessor.getter, receiver: accessor.isHostValue ? objectValue(id) : receiver ?? base)
                }
                return heap[id].argumentMap?[key]?.value ?? value
            }
        case .string(let s):
            nextOwner = prototypes["String"]
            if key == .string(Units("length".utf16)) { return .number(Double(s.count)) }
            if let n = arrayIndex(key), UInt64(n) < UInt64(s.count) { return .string([s[Int(n)]]) }
        default: nextOwner = objectID(base) ?? prototype(of:base)
        }
        return try inheritedProperty(nextOwner, key, receiver: receiver ?? base, bindingName: bindingName)
    }

    private func inheritedProperty(_ prototype: Int?, _ key: PropertyKey, receiver: Value, bindingName: String?) throws -> Value {
        var next = prototype
        while let id = next {
            switch heap.ordinaryDataLookup(id, key) {
            case .value(let value): return value
            case .parent(let parent): next = parent; continue
            case .exotic: break
            }
            if let p = heap[id].proxy { return try proxyOperation(p, "get", [key.value, receiver]) }
            if let entry = heap[id].virtualGetter, entry.key == key { return try readAccessor(entry.getter, receiver:receiver) }
            if let host = heap[id].indexedHost, let index = arrayIndex(key), let value = host.item(index) { return value }
            if let v = heap[id].view, v.kind != nil, let i = numericIndex(key) { return v.get(i) }
            if heap[id].deferredModule != nil { try ensureDeferredEvaluation(id, key: key) }
            if case .string(let k) = key, let b = heap[id].moduleBindings?[k] { return try moduleValue(b) }
            if let value = heap[id].values[key] {
                if let accessor = heap[id].accessors[key] {
                    return try readAccessor(accessor.getter, receiver: accessor.isHostValue ? objectValue(id) : receiver)
                }
                return heap[id].argumentMap?[key]?.value ?? value
            }
            next = heap[id].prototype
        }
        if let bindingName { throw missingVariable(bindingName) }
        return .undefined
    }

    func setProperty(_ id: Int, _ key: Units, _ value: Value, throwing: Bool = false) throws {
        try setProperty(id, .string(key), value, throwing: throwing)
    }

    func setProperty(_ id: Int, _ key: PropertyKey, _ value: Value, throwing: Bool = false) throws {
        observeClassName(id,key)
        if heap.setWritableOrdinaryProperty(id, key, value) { return }
        if heap.read(id,{ $0.indexedHost }) != nil, arrayIndex(key) != nil {
            let success = try reflect("Reflect.set", [objectValue(id), key.value, value])
            if !success.booleanValue(in: self) && (throwing || frame.strict) { throw typeError("Cannot set indexed properties on this object") }
            return
        }
        if let v = heap.read(id,{ $0.view }), v.kind != nil, let i = numericIndex(key) { try writeElement(v, i, value); return }
        var owner: Int? = id
        while let current = owner {
            if heap.read(current,{ $0.wasmAggregate }) != nil { throw typeError("Cannot set property for WebAssembly GC object") }
            if heap.read(current,{ $0.moduleBindings }) != nil {
                if throwing || frame.strict { throw typeError("Attempted to assign to readonly property.") }
                return
            }
            if let p = heap.read(current,{ $0.proxy }) {
                _ = try proxyOperation(p, "set", [key.value, value, objectValue(id)], throwing: throwing || frame.strict)
                return
            }
            if let v = heap.read(current,{ $0.view }), v.kind != nil, let i = numericIndex(key) {
                if i < 0 || i >= v.length { return }
                break
            }
            if heap.read(current,{ $0.indexedHost })?.contains(key) == true {
                if throwing || frame.strict { throw typeError("Attempted to assign to readonly property.") }
                return
            }
            if heap.read(current,{ $0.values[key] }) != nil {
                if let accessor = heap.read(current,{ $0.accessors[key] }) {
                    if accessor.isHostValue {
                        if heap.read(current,{ $0.readOnly.contains(key) }) {
                            if throwing || frame.strict { throw typeError("Attempted to assign to readonly property.") }
                            return
                        }
                        if current != id || accessor.setter.same(.undefined) { break }
                        let result = try invokeCallback(accessor.setter, receiver:objectValue(id), arguments:[value])
                        if !result.booleanValue(in:self) && (throwing || frame.strict) { throw typeError("Attempted to assign to readonly property.") }
                        return
                    }
                    if !accessor.setter.same(.undefined) { _ = try invokeCallback(accessor.setter, receiver: objectValue(id), arguments: [value]) }
                    else if throwing || frame.strict { throw typeError("Attempted to assign to readonly property.") }
                    return
                }
                // JSC allows an ordinary receiver to shadow an inherited String wrapper index.
                if current != id && heap.read(current,{ $0.boxedStringIndex(key) }) { break }
                if heap.read(current,{ $0.readOnly.contains(key) }) {
                    if throwing || frame.strict { throw typeError("Attempted to assign to readonly property.") }
                    return
                }
                break
            }
            owner = heap.read(current,{ $0.prototype })
        }
        if !heap.read(id,{ $0.extensible }) && heap.read(id,{ $0.values[key] }) == nil {
            if throwing || frame.strict { throw typeError("Attempting to define property on object that is not extensible.") }
            return
        }
        if heap.read(id,{ $0.arrayLength }) != nil && (key == .string(Units("length".utf16)) || arrayIndex(key) != nil) {
            let exists = heap.read(id,{ $0.values[key] }) != nil
            let value = try key == .string(Units("length".utf16)) ? arrayLengthValue(value) : value
            let descriptor = exists ? PropertyDescriptor(value: value) :
                PropertyDescriptor(enumerable: true, configurable: true, writable: true, value: value)
            try defineOwn(id,key,descriptor,throwing:throwing || frame.strict)
            return
        }
        heap.update(id) { $0.set(key, value) }
    }

    typealias StackSite = (name: String, source: String, line: Int, column: Int)

    private func stackSite(_ f: Frame, instruction: Int? = nil) -> StackSite? {
        let index = instruction ?? f.pc - 1
        guard let source = f.program.source, f.program.offsets.indices.contains(index) else { return nil }
        let location = source.location(f.program.offsets[index])
        let name: String
        if let id = f.calleeID, let fn = heap[id].closure?.function {
            name = fn.name.isEmpty ? String(decoding:fn.inferredName ?? [],as:UTF16.self) : fn.name
        } else { name = f.program.topLevelName }
        return (name, source.name, location.line, location.column)
    }

    func inspectorStack(limit: Int) -> (sites: [StackSite], truncated: Bool) {
        var sites = [StackSite]()
        func append(_ frame: Frame) -> Bool {
            guard let site = stackSite(frame) else { return true }
            guard sites.count < limit else { return false }
            sites.append(site)
            return true
        }
        guard append(frame) else { return (sites, true) }
        for frame in callers.reversed() where !append(frame) { return (sites, true) }
        for (parents, suspended) in suspendedCallStacks.reversed() {
            guard append(suspended) else { return (sites, true) }
            for frame in parents.reversed() where !append(frame) { return (sites, true) }
        }
        return (sites, false)
    }

    private func stackLine(_ f: Frame, instruction: Int? = nil) -> String? {
        guard let site = stackSite(f, instruction:instruction) else { return nil }
        let position = site.source.isEmpty ? "" : "\(site.source):\(site.line):\(site.column)"
        return site.name + "@" + position
    }

    func drainShellJobs() throws {
        let previous = checkpointStack
        checkpointStack = ["drainMicrotasks@[native code]"]
        for f in [frame] + callers.reversed() {
            if let line = stackLine(f) { checkpointStack.append(line) }
        }
        checkpointStack += previous
        defer { checkpointStack = previous }
        try drainJobs()
    }

    func captureStackTrace(on target: Value, skipping caller: Value) throws -> Value {
        guard let id = objectID(target) else { throw typeError("captureStackTrace expects the first argument to be an object") }
        var captured = HeapObject()
        captureErrorStack(&captured, skipping:isCallable(caller) ? caller : nil)
        let key = Units("stack".utf16)
        heap[id].hidden("stack", captured.values[key] ?? .string([]))
        heap[id].readOnly.remove(.string(key))
        heap[id].permanent.remove(.string(key))
        return .undefined
    }

    func captureErrorStack(_ error: inout HeapObject, skipping caller: Value? = nil) {
        let key = Units("stackTraceLimit".utf16)
        guard let ctor = objectID(builtin("Error")), heap[ctor].accessors[key] == nil,
              case .number(let limit) = heap[ctor].values[key], limit >= 1 else { return }
        var lines: [String] = []
        var foundCaller = caller == nil
        func append(_ f: Frame) {
            if !foundCaller, let caller {
                foundCaller = f.nativeCaller?.same(caller) == true || f.calleeID.map { objectValue($0).same(caller) } == true
                return
            }
            guard Double(lines.count + 1) <= limit else { return }
            if case .constructor(let name, _)? = f.nativeCaller {
                lines.append((name.split(separator:".").last.map(String.init) ?? name) + "@[native code]")
                return
            }
            guard let site = stackSite(f) else { return }
            if lines.isEmpty {
                error.hidden("line", .number(Double(site.line)))
                error.hidden("column", .number(Double(site.column)))
                if !site.source.isEmpty { error.hidden("sourceURL", .string(Units(site.source.utf16))) }
            }
            let position = site.source.isEmpty ? "" : "\(site.source):\(site.line):\(site.column)"
            lines.append(site.name + "@" + position)
        }
        append(frame)
        for caller in callers.reversed() {
            if Double(lines.count + 1) > limit { break }
            append(caller)
        }
        for (parents, suspended) in suspendedCallStacks.reversed() {
            if Double(lines.count + 1) > limit { break }
            append(suspended)
            for parent in parents.reversed() {
                if Double(lines.count + 1) > limit { break }
                append(parent)
            }
        }
        if foundCaller, let root = resumedPromise {
            var asyncLines: [String] = []
            var record: PromiseRecord? = root
            var seen = Set<ObjectIdentifier>()
            while shellFeatures.asyncStackTrace, let current = record,
                  Double(asyncLines.count + 1) <= limit, seen.insert(ObjectIdentifier(current)).inserted {
                if let site = current.awaitSite { asyncLines.append("async " + site) }
                record = current.awaitParent
            }
            let insertion = lines.endIndex
            for line in checkpointStack {
                guard Double(lines.count + 1) <= limit else { break }
                lines.append(line)
            }
            lines.insert(contentsOf:asyncLines, at:insertion)
        }
        if !lines.isEmpty { error.hidden("stack", .string(Units(lines.joined(separator:"\n").utf16))) }
    }

    func stackOverflow() -> GuestThrow {
        GuestThrow(value:newError("RangeError",message:Units("Maximum call stack size exceeded.".utf16)))
    }

    func nonObjectArgumentError(_ value: Value) -> GuestThrow {
        nullPropertyError(value, frame.program.sourceAt[frame.pc-1])
    }

    func nullPropertyError(_ base: Value, _ source: Slice<Units>?) -> GuestThrow {
        let value: String
        switch base {
        case .null: value = "null"
        case .number(let n): value = numberText(n)
        case .bool(let b): value = b ? "true" : "false"
        default: value = "undefined"
        }
        let context = source.map { " (evaluating '\(String(decoding:$0,as:UTF16.self))')" } ?? ""
        return GuestThrow(value:newError("TypeError",message:Units((value + " is not an object" + context).utf16)))
    }

    private func indexedRead(_ base: Value, _ raw: Value, source: @autoclosure () -> Slice<Units>?) throws -> Value {
        if case .object(let id) = base, case .number(let number) = raw, let index = Int(exactly:number),
           let value = heap.indexedValue(id, at:index) { return value }
        guard !base.same(.null), !base.same(.undefined) else { throw nullPropertyError(base, source()) }
        return try property(base, propertyKey(raw))
    }

    private func missingVariable(_ name: String) -> GuestThrow {
        GuestThrow(value: newError("ReferenceError", message: Units("Can't find variable: \(name)".utf16)))
    }

    func uninitializedBinding(_ name: String) -> GuestThrow {
        GuestThrow(value: newError("ReferenceError", message: Units("Cannot access '\(name)' before initialization.".utf16)))
    }

    private func thisValue() throws -> Value {
        try frame.binding?.thisValue(in:self) ?? frame.receiver
    }

    private func read(_ operand: Operand, allowMissing: Bool = false) throws -> Value {
        switch operand {
        case .value(let v): return v
        case .name(let name, let environment, let site):
            if let id = environment {
                if let slot = site?.writableLocalSlot, let value = scopes[id].values[slot:slot] { return value }
                if let alias = scopes[id].imports[Units(name.utf16)] { return try moduleValue(alias) }
                if id == rootScope && (scopes[rootScope].kinds[name] == nil || scopes[rootScope].kinds[name] == .variable) { return try property(.object(global), Units(name.utf16)) }
                guard let v = scopes[id].values[name] else {
                    if name == "arguments", frame.initializingParameters != id,
                       let arguments = scopes[id].argumentsBeforeDestructuring { return arguments }
                    throw uninitializedBinding(name)
                }
                return v
            }
            if shellOutput == nil && otherGlobals.contains(name) { throw Problem.unsupported("global \(name)") }
            if allowMissing { return .undefined }
            throw missingVariable(name)
        case .privateMember(let base, let key, let source): return try readPrivate(base,key,source:source)
        case .superMember(let base, let raw):
            let receiver = try thisValue()
            return try property(base, propertyKey(raw), receiver:receiver)
        case .objectBinding(let base, let name):
            return try property(base, .string(Units(name.utf16)), bindingName:name)
        case .property(let base, let raw, let source):
            return try indexedRead(base,raw,source:source)
        case .objectPattern, .callee, .iterator, .arguments: throw InterpreterFault.invalidProgram
        }
    }

    private func store(_ ref: Operand, _ value: Value, initialize: Bool = false) throws {
        switch ref {
        case .name(let name, let environment, let site):
            if let id = environment, let slot = site?.writableLocalSlot {
                scopes[id].values[slot:slot] = value
                return
            }
            if !initialize, let site, let index = globalSlot(site, writing:true) {
                heap.update(global) { $0.values[globalSlot:index] = value }
                return
            }
            let key = site?.key ?? Units(name.utf16)
            if let id = environment, id != rootScope || (scopes[id].kinds[key] != nil && scopes[id].kinds[key] != .variable) {
                if scopes[id].imports[key] != nil { throw typeError("Attempted to assign to readonly property.") }
                if !initialize && scopes[id].kinds[key] == nil && !frame.strict {
                    scopes[id].kinds[key] = .mutable
                    scopes[id].deletable.insert(key)
                    scopes[id].values[key] = value
                    return
                }
                if !initialize {
                    guard scopes[id].values[key] != nil else {
                        if name == "arguments", frame.initializingParameters != id,
                           scopes[id].argumentsBeforeDestructuring != nil {
                            scopes[id].argumentsBeforeDestructuring = value
                            return
                        }
                        throw uninitializedBinding(name)
                    }
                    if scopes[id].kinds[key] == .functionName && !frame.strict { return }
                    guard scopes[id].kinds[key] != .functionName && scopes[id].kinds[key] != .constant else { throw typeError("Attempted to assign to readonly property.") }
                }
                // Shell redeclarations can reinitialize an observed constant. Its
                // initializer can even call the switch before the new value is stored.
                if initialize { scopes[id].layoutWatch?.invalidate() }
                if initialize && name == "arguments" { scopes[id].argumentsBeforeDestructuring = nil }
                scopes[id].values[key] = value
                return
            }
            if environment == rootScope, heap[global].values[key] != nil,
               heap[global].accessors[key] == nil, !heap[global].readOnly.contains(key) {
                heap[global].values[key] = value
                return
            }
            if ["undefined", "Infinity", "NaN"].contains(name) {
                if frame.strict { throw typeError("Attempted to assign to readonly property.") }
                return
            }
            if frame.strict {
                guard try hasProperty(.object(global), key) else { throw missingVariable(name) }
            }
            try setProperty(global, key, value)
        case .privateMember(let base, let key, let source): try writePrivate(base,key,value,source:frame.program.sourceAt[frame.pc-1] ?? source)
        case .superMember(let base, let raw):
            let receiver = try thisValue()
            let result = try reflect("Reflect.set", [base, propertyKey(raw).value, value, receiver])
            if !result.booleanValue(in:self) && frame.strict { throw Problem.js("TypeError") }
        case .objectBinding(let base, let name):
            let key = Units(name.utf16)
            let exists = try hasProperty(base, key)
            if !exists && frame.strict { throw missingVariable(name) }
            guard let id = objectID(base) else { throw InterpreterFault.invalidProgram }
            try setProperty(id, key, value)
        case .property(let base, let raw, let source):
            if case .object(let id) = base, case .number(let number) = raw, let index = Int(exactly:number) {
                if heap.setPackedArrayElement(id, at:index, to:value) { return }
                if let view = heap.read(id, { $0.view }), view.kind != nil {
                    try writeElement(view, index, value)
                    return
                }
            }
            if base.same(.null) || base.same(.undefined) { throw nullPropertyError(base, frame.program.sourceAt[frame.pc-1] ?? source) }
            let key = try propertyKey(raw)
            if let id = objectID(base) { try setProperty(id, key, value) }
            else {
                let obj = try requireObject(base)
                let ok = try reflect("Reflect.set", [obj, key.value, value, base])
                if !ok.booleanValue(in:self) && frame.strict { throw typeError("Attempted to assign to readonly property.") }
            }
        default: throw InterpreterFault.invalidProgram
        }
    }

    // A read-modify-write operation evaluates ToPropertyKey once when it
    // reads the member. Simple assignment defers conversion until the write.
    private func readWriteReference(_ ref: Operand) throws -> Operand {
        if case .superMember(let base, let raw) = ref {
            return try .superMember(base, propertyKey(raw).value)
        }
        guard case .property(let base, let raw, let source) = ref else { return ref }
        guard !base.same(.undefined), !base.same(.null) else { throw nullPropertyError(base, source) }
        // A primitive array index cannot run guest code during ToPropertyKey.
        // Keeping it numeric lets both halves of a compound update use the slot.
        if case .number(let n) = raw, let index = UInt32(exactly:n), index < UInt32.max { return ref }
        return try .property(base, propertyKey(raw).value, source)
    }

    private func pop() throws -> Operand {
        guard let v = frame.stack.popLast() else { throw InterpreterFault.invalidProgram }
        return v
    }
    private func popValue() throws -> Value {
        let operand = try pop()
        if case .value(let value) = operand { return value }
        return try read(operand)
    }
    private func push(_ v: Value) { frame.stack.append(.value(v)) }

    func browserHandler(_ body: String, parameter: String, origin: String, scopeObjects: [Value], nestingLimit: Int? = nil) throws -> Value {
        guard body.utf8.count <= scriptByteLimit else { throw Problem.limit("event handler size") }
        var parser = try Parser(Units(body.utf16), origin: origin, nestingLimit: nestingLimit ?? parserNestingLimit, hasParserStackSpace: hasParserStackSpace,explicitResources:shellFeatures.resources, deferredImports:shellFeatures.deferredImports)
        let code = try parser.dynamicFunction(Parameters([parameter]), source: Units(body.utf16))
        var environment = rootScope
        for object in scopeObjects {
            environment = scope(environment)
            scopes[environment].withBase = object
        }
        return function(code, outer: environment)
    }

    func browserAsyncFunction(_ body: String, names: [String], origin: String) throws -> Value {
        var remaining = scriptByteLimit
        guard body.utf8.count <= remaining else { throw Problem.limit("async application script size") }
        remaining -= body.utf8.count
        for name in names {
            guard name.utf8.count < remaining else { throw Problem.limit("async application parameters") }
            remaining -= name.utf8.count + 1
        }
        let parameters = names.joined(separator: ",")
        let source = "(async function(" + parameters + "){" + body + "})"
        var signature = try Parser(Units(parameters.utf16), origin: origin, nestingLimit: parserNestingLimit, hasParserStackSpace: hasParserStackSpace, explicitResources: shellFeatures.resources, deferredImports: shellFeatures.deferredImports)
        var parser = try Parser(Units(body.utf16), origin: origin, nestingLimit: parserNestingLimit, hasParserStackSpace: hasParserStackSpace, explicitResources: shellFeatures.resources, deferredImports: shellFeatures.deferredImports)
        let args = try signature.dynamicParameters(generator: false, asynchronous: true)
        let code = try parser.dynamicFunction(args, source: Units(source.utf16), asynchronous: true)
        return function(code, outer: rootScope)
    }

    var browserScriptOrigin: String? { frame.program.origin }

    func beginBrowserCallback() { steps = 0 }

    func compileShellBuiltin(_ source: Units) throws -> Value {
        guard shellFeatures.dollarVM, source.count <= stringUnitLimit else { throw Problem.limit("shell builtin source") }
        var parser = try Parser(source, nestingLimit:parserNestingLimit, hasParserStackSpace:hasParserStackSpace, shellBuiltinRealm:activeRealm)
        let script = try parser.parse()
        guard script.code.count == 2, case .closure(let code) = script.code[0], case .complete = script.code[1] else { throw Problem.js("SyntaxError") }
        return function(code.updating { $0.constructible = false },namedExpression:true,outer:rootScope)
    }

    var shellArgumentCount: Int { frame.parameterArguments.count }
    func shellArgument(at index: Int) -> Value {
        guard frame.parameterArguments.indices.contains(index) else { return .undefined }
        if let id = frame.calleeID, let parameters = heap[id].closure?.function.parameters,
           parameters.simple, parameters.items.indices.contains(index), case .name(let name) = parameters.items[index],
           let current = scopes[frame.variableEnvironment].values[name] { return current }
        return frame.parameterArguments[index]
    }

    private func function(_ code: FunctionCode, namedExpression: Bool = false, outer: ScopeHandle? = nil) -> Value {
        let parent = outer ?? frame.environment
        let env = namedExpression && code.bindsName ? scope(parent, [Units(code.name.utf16): .functionName]) : parent
        var name = code.inferredName ?? Units(code.name.utf16)
        if code.usesComputedName, case .value(let key) = frame.stack.last {
            switch key {
            case .symbol(let symbol): name = PropertyKey.symbol(symbol).functionName
            case .string(let units): name = units
            default: break
            }
        }
        let namedCode = code.usesComputedName ? code.updating { $0.inferredName = name } : code
        let body = Closure(function: namedCode, environment: env, variableEnvironment: outer == nil ? frame.variableEnvironment : rootScope,
                           lexicalThis: frame.binding ?? CallBinding(frame.receiver))
        var fn = HeapObject(prototype: prototypes[code.generator ? (code.asynchronous ? "AsyncGeneratorFunction" : "GeneratorFunction") : code.asynchronous ? "AsyncFunction" : "Function"], closure: body)
        if let initial = code.preparation.initialProperties, initial.name == name {
            fn.values = initial.values
        } else {
            fn.set(Units("length".utf16), .number(Double(code.parameters.length)))
            fn.set(Units("name".utf16), .string(name))
            if !code.constructible, !code.generator, !code.usesComputedName {
                code.preparation.initialProperties = (name,fn.values)
            }
        }
        fn.nonEnumerable = FunctionPreparation.attributes
        fn.readOnly = FunctionPreparation.attributes
        let id = heap.count
        let result = allocate(fn)
        if code.constructible || code.generator {
            var proto = HeapObject(prototype: prototypes[code.generator ? (code.asynchronous ? "%AsyncGeneratorPrototype%" : "%GeneratorPrototype%") : "Object"])
            if !code.generator { proto.hidden("constructor", result) }
            let p = allocate(proto)
            heap[id].hidden("prototype", p)
            heap[id].permanent.insert(Units("prototype".utf16))
        }
        if env != parent { scopes[env].values[code.name] = result }
        return result
    }

    private func instantiate(_ program: Program, globalScript: Bool, evalVars: ScopeHandle? = nil,
                             excludedFunctions: Set<Units> = []) throws {
        let lexical = frame.environment, vars = evalVars ?? lexical
        let fromEval = evalVars != nil && !globalScript
        if globalScript || vars == rootScope {
            for (name, kind) in program.bindings {
                let prior = scopes[rootScope].kinds[name]
                if (globalScript || kind == .variable), let prior, prior != .variable {
                    if globalScript, allowInteractiveLexicalRedeclaration, kind != .variable { continue }
                    if globalScript, allowGlobalConstRedeclaration, !program.strict, kind == .constant, prior == .constant { continue }
                    let text = String(decoding:name, as:UTF16.self)
                    throw GuestThrow(value:newError("SyntaxError", message:Units("Can't create duplicate variable: '\(text)'".utf16)))
                }
                if globalScript, kind != .variable, heap[global].permanent.contains(name) {
                    let text = String(decoding:name, as:UTF16.self)
                    throw GuestThrow(value:newError("SyntaxError", message:Units("Can't create duplicate variable that shadows a global property: '\(text)'".utf16)))
                }
            }
            for declaration in program.declarations {
                let name = Units(declaration.name.utf16)
                guard program.bindings[name] == .variable else { continue }
                if heap[global].values[name] == nil ? !heap[global].extensible :
                    heap[global].permanent.contains(name) && (heap[global].accessors[name] != nil || heap[global].readOnly.contains(name) || heap[global].nonEnumerable.contains(name)) {
                    throw typeError("Can't declare global function '\(declaration.name)': property must be either configurable or both writable and enumerable")
                }
            }
            if !heap[global].extensible {
                for (name, kind) in program.bindings where kind == .variable && heap[global].values[name] == nil {
                    throw typeError("Can't declare global variable '\(String(decoding:name, as:UTF16.self))': global object must be extensible")
                }
            }
        }
        func createVar(_ name: Units) {
            let new = scopes[vars].kinds[name] == nil
            scopes[vars].kinds[name] = .variable
            if vars == rootScope {
                if heap[global].values[name] == nil {
                    heap[global].set(name, .undefined)
                    if !fromEval { heap[global].permanent.insert(name) }
                }
            } else {
                if scopes[vars].values[name] == nil { scopes[vars].values[name] = .undefined }
                if new && fromEval { scopes[vars].deletable.insert(name) }
            }
        }
        for (name, kind) in program.bindings {
            if kind == .variable { createVar(name) }
            else if globalScript, allowInteractiveLexicalRedeclaration, let prior = scopes[lexical].kinds[name], prior != .variable { continue }
            else { scopes[lexical].kinds[name] = kind }
        }
        for code in program.declarations {
            let name = Units(code.name.utf16), value = function(code)
            if program.bindings[name] != .variable { scopes[lexical].values[name] = value }
            else if vars != rootScope { scopes[vars].values[name] = value }
            else {
                let key = PropertyKey.string(name)
                if !heap[global].permanent.contains(key) {
                    try defineOwn(global, key, PropertyDescriptor(enumerable: true, configurable: fromEval, writable: true, value: value))
                } else { try setProperty(global, key, value, throwing: true) }
            }
        }
        for (pc, name) in program.annexDeclarations {
            if excludedFunctions.contains(name) { continue }
            var env: ScopeHandle? = lexical, blocked = false
            while let id = env {
                if let kind = scopes[id].kinds[name], kind != .variable && scopes[id].catchName != name { blocked = true; break }
                if id == vars { break }
                env = scopes[id].parent
            }
            if blocked || vars == rootScope && !heap[global].extensible && heap[global].values[name] == nil { continue }
            createVar(name)
            frame.annexCopies.insert(pc)
        }
    }

    private var activeScriptOrigin: String? {
        if frame.executable !== nativeProgram { return frame.program.origin }
        for (parents, outer) in suspendedCallStacks.reversed() {
            if outer.executable !== nativeProgram { return outer.program.origin }
            if let guest = parents.last(where:{ $0.executable !== nativeProgram }) { return guest.program.origin }
        }
        return nil
    }

    func evaluateText(_ text: Units, direct: Bool, globalScript: Bool = false, origin: String? = nil, shadowParse: Bool = false) throws -> Value {
        guard browserCanCompile?(String(decoding: text, as: UTF16.self)) ?? allowsStringCompilation else { throw Problem.js("EvalError") }
        return try executeScriptText(text, direct: direct, globalScript: globalScript, origin: origin, shadowParse: shadowParse)
    }

    /// WebDriver supplies a host script in the global scope, as WKWebView does for application scripts.
    func evaluateWebDriverFunction(_ text: Units) throws -> Value {
        try executeScriptText(text, direct: false, globalScript: true, origin: nil, shadowParse: false)
    }

    private func executeScriptText(_ text: Units, direct: Bool, globalScript: Bool, origin: String?, shadowParse: Bool) throws -> Value {
        guard text.count <= (shellOutput == nil ? scriptByteLimit : stringUnitLimit) else { throw Problem.limit("nested script size") }
        guard reentries < callbackNestingLimit else { throw stackOverflow() }
        let outer = frame, saved = callers
        let base = direct ? frame.environment : rootScope
        var names: Set<Units> = []
        var env: ScopeHandle? = direct ? frame.environment : nil
        while let id = env { names.formUnion(scopes[id].privateNames.keys); env = scopes[id].parent }
        let binding = direct ? frame.binding : nil
        var parser = try Parser(text, strict: direct && frame.strict,
                                privateNames: names, superProperty: binding?.home != nil,
                                superCall: binding?.function.flatMap { heap[$0].classDefinition?.derived } == true,
                                newTarget: binding?.function != nil,
                                inInitializer: binding?.function.flatMap { heap[$0].closure?.function.fieldInitializer } == true,
                                origin: origin ?? activeScriptOrigin,sourceName:origin ?? "",nestingLimit:parserNestingLimit, hasParserStackSpace:hasParserStackSpace,explicitResources:shellFeatures.resources, deferredImports:shellFeatures.deferredImports)
        var program: Program
        do {
            if !direct, !globalScript, !shadowParse, origin == nil, text.count >= 4096 {
                program = try parser.parseIndirectEval(using:realmRecords[activeRealm].evalDeclarations)
            } else {
                program = try parser.parse()
            }
        } catch Problem.js("SyntaxError", nil) {
            if shadowParse { throw ShadowSyntaxError(message: parser.syntaxDiagnostic.message) }
            throw GuestThrow(value:newError("SyntaxError", message:Units(parser.syntaxDiagnostic.message.utf16)))
        }
        if !globalScript { program.topLevelName = "eval code" }
        let lexical = globalScript ? rootScope : scope(base)
        let vars = program.strict && !globalScript ? lexical : direct ? outer.variableEnvironment : rootScope
        if !globalScript, !program.strict {
            for (name, kind) in program.bindings where kind == .variable {
                var env: ScopeHandle? = base
                while let id = env {
                    if let old = scopes[id].kinds[name], old != .variable && scopes[id].catchName != name {
                        let text = String(decoding:name, as:UTF16.self)
                        throw GuestThrow(value:newError("SyntaxError", message:Units("Can't create duplicate variable in eval: '\(text)'".utf16)))
                    }
                    if id == vars { break }
                    env = scopes[id].parent
                }
            }
        }
        callbackBarriers.append((callbackWatermark,[]))
        defer { callbackBarriers.removeLast() }
        reentries += 1
        suspendedCallStacks.append((saved, outer))
        defer { suspendedCallStacks.removeLast(); frame = outer; callers = saved; reentries -= 1 }
        frame = Frame(realm:activeRealm, executable:ExecutableProgram(program), environment: lexical, receiver: direct ? outer.receiver : .object(global), binding: binding, variableEnvironment: vars)
        callers = []
        try instantiate(program, globalScript: globalScript, evalVars: vars)
        try execute()
        return frame.completion
    }

    private func invoke(_ target: Value, receiver: Value, arguments: [Value], construct: Bool, directEval: Bool = false, newTarget: Value? = nil, tail: Bool = false) throws {
        let parent = activeRealm
        switch target {
        case .constructor(_,let id): activeRealm = id
        case .object(let id):
            if let owner = heap.read(id, { $0.proxy == nil && $0.bound == nil ? $0.realmID : nil }) {
                activeRealm = owner
            }
        default: break
        }
        defer { activeRealm = parent }
        do { try invokeInRealm(target,receiver:receiver,arguments:arguments,construct:construct,directEval:directEval && parent == activeRealm,newTarget:newTarget,tail:tail) }
        catch Problem.js(let name, let detail) where activeRealm != parent { throw GuestThrow(value:newError(name,detail:detail)) }
    }

    private func invokeInRealm(_ target: Value, receiver: Value, arguments: [Value], construct: Bool, directEval: Bool = false, newTarget: Value? = nil, tail: Bool) throws {
        let actualTarget = construct ? (newTarget ?? target) : .undefined
        if construct, case .object(let id) = target, heap.read(id,{ $0.shellHiddenValue }) != nil {
            throw typeError("object is not a constructor")
        }
        if case .object(let id) = target, heap.read(id,{ $0.masqueradesAsUndefined }) {
            guard !construct else { throw Problem.js("TypeError") }
            push(.null)
            return
        }
        if case .object(let id) = target, let p = heap.read(id,{ $0.proxy }) {
            guard construct ? p.constructible : p.callable else { throw Problem.js("TypeError") }
            push(try callProxy(p,owner:heap.read(id,{ $0.realmID }),caller:frame.realm,receiver:receiver,
                               arguments:arguments,newTarget:construct ? actualTarget : nil))
            return
        }
        if case .object(let id) = target, heap.read(id,{ $0.bound }) != nil {
            var function = target, boundReceiver = receiver, constructor = actualTarget
            var prefixes: [[Value]] = [], count = arguments.count
            while case .object(let id) = function, let bound = heap.read(id,{ $0.bound }) {
                guard callers.count + prefixes.count < 1024, bound.arguments.count <= 100_000 - count else { throw stackOverflow() }
                if constructor.same(function) { constructor = bound.target }
                function = bound.target
                boundReceiver = bound.receiver
                count += bound.arguments.count
                prefixes.append(bound.arguments)
            }
            var combined: [Value] = []
            combined.reserveCapacity(count)
            for prefix in prefixes.reversed() { combined.append(contentsOf:prefix) }
            combined.append(contentsOf:arguments)
            callRedirectDepth += 1
            defer { callRedirectDepth -= 1 }
            try invoke(function, receiver:boundReceiver, arguments:combined, construct:construct, newTarget:constructor, tail:tail)
            return
        }
        if case .object(let id) = target, let callback = heap.read(id,{ $0.nativeClosure }) {
            guard !construct else { throw Problem.js("TypeError") }
            push(try callback.body(self, receiver, arguments))
            return
        }
        if case .object(let id) = target, id == realmRecords[heap.read(id,{ $0.realmID })].prototypes["Function"] {
            if construct { throw Problem.js("TypeError") }
            push(.undefined)
            return
        }
        if case .constructor(let name,_) = target {
            if !construct {
                switch name {
                case "decodeURI", "decodeURIComponent":
                    if case .string(let units) = arguments.first {
                        push(try .string(uriTransform(name, units)))
                        return
                    }
                case "String.fromCharCode":
                    if arguments.count == 1, case .number(let n) = arguments[0] {
                        push(.string([UInt16(truncatingIfNeeded:uint32(n))]))
                        return
                    }
                    if arguments.count == 2, case .number(let a) = arguments[0], case .number(let b) = arguments[1] {
                        push(.string([UInt16(truncatingIfNeeded: uint32(a)), UInt16(truncatingIfNeeded: uint32(b))]))
                        return
                    }
                default: break
                }
            }
            if name == "SuppressedError" || name == "DisposableStack" || name == "AsyncDisposableStack" {
                push(try disposalConstructor(name, arguments, newTarget:actualTarget))
                return
            }
            if temporalConstructors.contains(name) {
                push(try temporalConstructor(name, arguments, newTarget:actualTarget))
                return
            }
            if name == "Date", construct, actualTarget.same(target), arguments.count == 1,
               case .number(let number) = arguments[0] {
                push(allocate(HeapObject(dateValue:JSCalendar.clip(number), prototype:prototypes["Date"])))
                return
            }
            if !construct, name == "Date.prototype.getTimezoneOffset" || name == "Date.prototype.setTime",
               case .object(let id) = receiver, let time = heap.read(id,{ $0.dateValue }) {
                switch name {
                case "Date.prototype.getTimezoneOffset":
                    push(.number(time.isFinite ? Double(-dateOffsets.seconds(at:time)) / 60 : .nan))
                    return
                case "Date.prototype.setTime":
                    let time = JSCalendar.clip(try numberValue(arguments.first ?? .undefined))
                    heap[id].dateValue = time
                    push(.number(time))
                    return
                default: break
                }
            }
            if wasmConstructors.contains(name), !wasmErrors.contains(name) {
                guard construct else { throw typeError("calling " + name + " constructor without new is invalid") }
                push(try wasmConstruct(name,args:arguments,target:actualTarget))
                return
            }
            if errorClasses.contains(name) || wasmErrors.contains(name) {
                let prototype = try constructorPrototype(construct ? actualTarget : target, default:name)
                push(try constructError(name,prototype:prototype,args:arguments))
                return
            }
            if name == "Iterator" {
                guard construct, !actualTarget.same(target) else { throw Problem.js("TypeError") }
                let proto = try constructorPrototype(actualTarget,default:"Iterator")
                push(allocate(HeapObject(prototype: proto)))
                return
            }
            if let kind = CollectionKind(rawValue: name) {
                guard construct else { throw typeError("calling \(name) constructor without new is invalid") }
                push(try constructCollection(kind, iterable: arguments.first ?? .undefined, newTarget: actualTarget))
                return
            }
            if name == "TestShell.runString" {
                let source = try textValue(arguments.first ?? .undefined)
                let parent = activeRealm, child = realmRecords.nextID
                _ = try createShellRealm()
                activeRealm = child
                defer { activeRealm = parent }
                let list = makeArray(Array(arguments.dropFirst()))
                heap[global].hidden("arguments",list)
                do { _ = try evaluateText(source,direct:false,globalScript:true) }
                catch Problem.js(let type, let detail) { throw GuestThrow(value:newError(type,detail:detail)) }
                push(.object(global))
                return
            }
            if name == "TestShell.asyncTestStart" || name == "TestShell.asyncTestPassed" {
                guard !construct else { throw Problem.js("TypeError") }
                if name.hasSuffix("Start") {
                    guard case .number(let n) = arguments.first, let count = UInt32(exactly:n) else {
                        throw GuestThrow(value:newError("Error",message:Units("Expected first argument to be a uint32".utf16)))
                    }
                    shellAsyncExpected &+= count
                } else { shellAsyncPassed &+= 1 }
                push(.undefined); return
            }
            if name == "TestShell.read" || name == "TestShell.readFile" {
                guard !construct, let readShellBytes else { throw Problem.js("TypeError") }
                let mode = try arguments.dropFirst().first.map { try textValue($0) }
                guard mode == nil || mode == Units("binary".utf16) || mode == Units("caller relative".utf16) else {
                    throw GuestThrow(value:newError("Error",message:Units("Expected 'binary' or 'caller relative' as second argument.".utf16)))
                }
                let path = String(decoding:try textValue(arguments.first ?? .undefined),as:UTF16.self)
                let bytes: [UInt8]
                do { bytes = try readShellBytes(path,mode == Units("caller relative".utf16) ? frame.program.origin : nil) }
                catch { throw GuestThrow(value:newError("Error",message:Units(("Could not open file: "+path).utf16))) }
                if mode == Units("binary".utf16) {
                    let buffer = try newBuffer(bytes.count)
                    try heap[buffer].byteStore?.replace(0..<bytes.count,with:bytes)
                    push(try makeView(buffer,offset:0,bytes:bytes.count,kind:.uint8))
                } else {
                    let decoded: String?
                    if #available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *) {
                        decoded = String(validating:bytes,as:UTF8.self)
                    } else {
                        let text = String(decoding:bytes,as:UTF8.self)
                        decoded = text.utf8.elementsEqual(bytes) ? text : nil
                    }
                    push(.string(decoded.map { Units($0.utf16) } ?? Units(bytes.map(UInt16.init))))
                }
                return
            }
            if name == "TestShell.load" {
                guard !construct, let readShellScript else { throw Problem.js("TypeError") }
                let path = String(decoding: try textValue(arguments.first ?? .undefined), as: UTF16.self)
                let relative = arguments.dropFirst().first?.same(.string(Units("caller relative".utf16))) == true
                let script: (origin: String, source: String)
                do { script = try readShellScript(path, relative ? frame.program.origin : nil) }
                catch { throw GuestThrow(value: newError("Error", message: Units("Could not open file.".utf16))) }
                push(try evaluateText(Units(script.source.utf16), direct: false, globalScript: true, origin: script.origin))
                return
            }
            if name == "$262.evalScript" {
                guard !construct else { throw Problem.js("TypeError") }
                let source = try textValue(arguments.first ?? .undefined)
                let target = try property(receiver,Units("global".utf16))
                guard let id = objectID(target), id == realmRecords[heap[id].realmID].global else {
                    throw GuestThrow(value:newError("Error",message:Units("Expected global to point to a global object".utf16)))
                }
                let owner = activeRealm
                activeRealm = heap[id].realmID
                defer { activeRealm = owner }
                do { push(try evaluateText(source,direct:false,globalScript:true)) }
                catch Problem.js(let name, let detail) { throw GuestThrow(value:newError(name,detail:detail)) }
                return
            }
            if name == "eval" || name == "TestShell.loadString" {
                if construct { throw Problem.js("TypeError") }
                let arg = arguments.first ?? .undefined
                if case .string(let text) = arg { push(try evaluateText(text, direct: directEval, globalScript: name != "eval")) }
                else if name == "eval" { push(arg) }
                else { push(try evaluateText(textValue(arg), direct: false, globalScript: true)) }
                return
            }
            if ["Function", "GeneratorFunction", "AsyncFunction", "AsyncGeneratorFunction"].contains(name) {
                push(try dynamicFunction(name, arguments:arguments, constructor:construct ? actualTarget : target))
                return
            }
            if name == "Function.prototype.call" || name == "Function.prototype.apply" {
                guard !construct else { throw Problem.js("TypeError") }
                guard isCallable(receiver) else { throw Problem.js("TypeError") }
                let args: [Value]
                if name.hasSuffix(".apply") {
                    let list = arguments.count > 1 ? arguments[1] : .undefined
                    if list.same(.null) || list.same(.undefined) { args = [] }
                    else {
                        guard objectID(list) != nil else {
                            let source = frame.program.sourceAt[frame.pc - 1].map { " (evaluating '" + String(decoding:$0,as:UTF16.self) + "')" } ?? ""
                            throw typeError("second argument to Function.prototype.apply must be an Array-like object" + source)
                        }
                        args = try arrayValues(list)
                    }
                } else { args = Array(arguments.dropFirst()) }
                // Bound host-side redirection independently of guest call frames.
                guard callRedirectDepth < 32 else { throw Problem.limit("indirect call nesting") }
                callRedirectDepth += 1
                defer { callRedirectDepth -= 1 }
                try invoke(receiver, receiver: arguments.first ?? .undefined, arguments: args, construct: false, tail: tail)
            } else {
                if construct, !actualTarget.same(target), let kind = IntlKind(rawValue: name) {
                    let parent = try constructorPrototype(actualTarget,default:name)
                    let value = try intlService(kind, name: name, receiver: receiver, args: arguments, construct: true)
                    if let id = objectID(value) { heap[id].prototype = parent }
                    push(value)
                    return
                }
                if construct && name == "RegExp" {
                    push(try regexNative(name, receiver, arguments, construct: true, newTarget: actualTarget)); return
                }
                if construct && !actualTarget.same(target) && binaryConstructors.contains(name) {
                    push(try makeBinary(name,arguments,construct:true,newTarget:actualTarget)); return
                }
                let result: Value
                if construct && !actualTarget.same(target) && name == "Object" {
                    result = allocate(HeapObject(prototype: prototypes["Object"]))
                } else {
                    let previous = activeNative
                    activeNative = target
                    defer { activeNative = previous }
                    result = try native(name, receiver, arguments, construct: construct)
                }
                if construct && !actualTarget.same(target), let id = objectID(result) {
                    heap[id].prototype = try constructorPrototype(actualTarget,default:name)
                }
                push(result)
            }
            return
        }
        guard case .object(let id) = target, let fn = heap.read(id, { $0.closure }) else { throw Problem.js("TypeError") }
        try invokeGuestFunction(id, fn, receiver:receiver, arguments:arguments, construct:construct, actualTarget:actualTarget, tail:tail)
    }

    private func dynamicFunction(_ name: String, arguments: [Value], constructor: Value) throws -> Value {
        guard browserCanCompile != nil || allowsStringCompilation else { throw Problem.js("EvalError") }
        let generator = name.contains("Generator"), asynchronous = name.hasPrefix("Async")
        let parts = try arguments.map(textValue)
        let limit = shellOutput == nil ? scriptByteLimit : stringUnitLimit
        var total = 0
        for part in parts {
            guard part.count + 1 <= limit - total else { throw Problem.limit("dynamic function size") }
            total += part.count + 1
        }
        let params = Units(parts.dropLast().joined(separator: [44])), body = parts.last ?? []
        let prefix = (asynchronous ? "async " : "") + (generator ? "function*" : "function") + " anonymous("
        let source = Units(prefix.utf16) + params + Units("\n) {\n".utf16) + body + Units("\n}".utf16)
        if browserCanCompile?(String(decoding: source, as: UTF16.self)) == false { throw Problem.js("EvalError") }
        if params.starts(with: [35,33]) || body.starts(with: [35,33]) { throw Problem.js("SyntaxError") }
        var signature = try Parser(params,origin:activeScriptOrigin,sourceName:"",initialHTMLClose:false,nestingLimit:parserNestingLimit, hasParserStackSpace:hasParserStackSpace,explicitResources:shellFeatures.resources, deferredImports:shellFeatures.deferredImports)
        var parser = try Parser(body,origin:activeScriptOrigin,sourceName:"",nestingLimit:parserNestingLimit, hasParserStackSpace:hasParserStackSpace,explicitResources:shellFeatures.resources, deferredImports:shellFeatures.deferredImports)
        let parameters: Parameters
        do { parameters = try signature.dynamicParameters(generator:generator, asynchronous:asynchronous) }
        catch Problem.js("SyntaxError", nil) { throw GuestThrow(value:newError("SyntaxError", message:Units(signature.syntaxDiagnostic.message.utf16))) }
        let code: FunctionCode
        do { code = try parser.dynamicFunction(parameters, source:source, generator:generator, asynchronous:asynchronous) }
        catch Problem.js("SyntaxError", nil) {
            var message = parser.syntaxDiagnostic.message
            // Parameter and body grammars are checked independently. For an
            // incomplete body JSC reports the token in the generated source.
            if message.hasPrefix("Unexpected end of script"),
               var generated = try? Parser(source,origin:activeScriptOrigin,sourceName:"",nestingLimit:parserNestingLimit,
                                           hasParserStackSpace:hasParserStackSpace,explicitResources:shellFeatures.resources,
                                           deferredImports:shellFeatures.deferredImports) {
                do { _ = try generated.parse() }
                catch Problem.js("SyntaxError", nil) { message = generated.syntaxDiagnostic.message }
            }
            throw GuestThrow(value:newError("SyntaxError",message:Units(message.utf16)))
        }
        let proto = try constructorPrototype(constructor, default:name)
        let result = function(code, outer: rootScope)
        if let id = objectID(result) { heap[id].prototype = proto }
        return result
    }

    // The plan contains only arithmetic and writes to one lexical binding.
    // No guest callback or VM poll can observe intermediate writes in the batch.
    private func callCapturedNumber(_ plan: (key: Units, function: NumericFunction), environment: ScopeHandle) -> Value? {
        guard plan.function.cost <= min(instructionBudget,nextPoll) - steps,
              let stored = plan.function.capturedRegister else { return nil }
        var current: ScopeHandle? = environment
        while let scope = current, scope != rootScope {
            let record = scopes[scope]
            guard record.withBase == nil, record.imports.isEmpty else { return nil }
            if let kind = record.kinds[plan.key] {
                guard kind == .mutable || kind == .variable,
                      case .number(let initial) = record.values[plan.key],
                      let result = plan.function.evaluate(registers:&blockRegisters,argument:{ _ in initial }) else { return nil }
                scopes[scope].values[plan.key] = .number(blockRegisters[stored])
                steps += plan.function.cost
                return .number(result)
            }
            current = record.parent
        }
        return nil
    }

    // A guarded callback traverses a bounded chain of forwarding methods.
    // Alternate input and output buffers instead of allocating at every hop.
    private var callbackInputs: [Value] = []
    private var callbackOutputs: [Value] = []

    func skippedCallbackCost(_ plan: CallbackPredicate, wrapper: Closure, receiver: Value, arguments: RegisterFunction.Arguments, budget: Int, binding: InlineCallback.Binding? = nil) -> Int? {
        guard plan.callback < arguments.count, reentries < callbackNestingLimit,
              !collectionDueAtDispatch,
              scopes.count < 249_996, heap.liveCount < heap.maximumLiveObjects,
              plan.rest == nil || canForwardFreshRest() else { return nil }
        guard plan.cost < budget else { return nil }
        // Compose the two receiver reads when the final condition only
        // observes the first object. No argument arrays or captured scope
        // are needed. Still resolve both methods and the guard on every call.
        if let binding, let first = binding.plan.projection, first.parameter == 0,
           binding.receiver != nil || first.receiverArguments.isEmpty,
           let value = plan.singleInput(arguments,receiver:wrapper.function.arrow ? wrapper.lexicalThis.receiver : receiver,in:self),
           case .object(let object) = value,
           let (method,_) = first.target.read(valueAt:{ _ in value },receiver:nil,realm:self),
           let fn = relayCallee(method), let next = fn.function.preparation.receiverProjection(fn.function),
           first.captures.indices.contains(next.parameter), let position = first.captures[next.parameter],
           let (target,_) = next.target.read(valueAt:{ _ in binding.argument(position) },receiver:nil,realm:self),
           let callback = relayCallee(target), let guarded = callback.function.body.guardedReturn,
           let condition = guarded.fieldCondition, next.receiverArguments.contains(condition.argument) {
            let cost = plan.cost + first.cost + next.cost + guarded.cost + 1
            guard cost + 6 < budget, !condition.result.booleanValue(in:self),
                  let spent = matchingFieldCost(condition,base:object) else { return nil }
            return cost + spent
        }
        var inputs: [Value] = [], outputs: [Value] = []
        swap(&inputs,&callbackInputs)
        swap(&outputs,&callbackOutputs)
        defer {
            inputs.removeAll(keepingCapacity:inputs.capacity <= 64)
            outputs.removeAll(keepingCapacity:outputs.capacity <= 64)
            swap(&inputs,&callbackInputs)
            swap(&outputs,&callbackOutputs)
        }
        guard plan.callArguments(arguments,receiver:wrapper.function.arrow ? wrapper.lexicalThis.receiver : receiver,
                                 in:self,into:&inputs,borrowingCallback:binding != nil) else { return nil }
        var target: Value, receiver = Value.undefined, cost = plan.cost
        if let binding {
            let forward = binding.plan.forward
            guard forward.cost < budget-cost,
                  let call = forward.prepare(in:self,arguments:inputs,receiver:binding.receiver,into:&outputs,
                      captured:{ binding.plan.captures[$0.key].flatMap(binding.argument) }) else { return nil }
            target = call.target
            receiver = call.receiver
            cost += forward.cost
            swap(&inputs,&outputs)
        } else { target = arguments[plan.callback] }
        // A forwarding call reads only primitive literals, parameters or
        // ordinary data. Replay the complete original call at any other
        // operation. Keep speculation bounded even for cyclic forwarders.
        for depth in (binding == nil ? 0 : 1)...6 {
            guard case .object(let id) = target,
                  let callback = heap.directClosure(id,realm:activeRealm), callback.function.preparation.called else { return nil }
            let body = callback.function.body
            if let guarded = body.guardedReturn, let condition = guarded.fieldCondition {
                // The innermost strict forwarder's return executes after the
                // callback has supplied its immediate value.
                let prefixCost = cost + (depth == 0 ? 0 : 1)
                guard prefixCost + guarded.cost + 6 < budget, !condition.result.booleanValue(in:self),
                      inputs.indices.contains(condition.argument), case .object(let base) = inputs[condition.argument],
                      let guardCost = matchingFieldCost(condition,base:base) else { return nil }
                return prefixCost + guarded.cost + guardCost
            }
            guard case .forwardingCall(let forward,_) = body.code.first else {
                let preparation = callback.function.preparation
                if !preparation.triedCallbackEntry {
                    preparation.triedCallbackEntry = true
                    preparation.callbackEntry = RegisterFunction(callback.function,callbackProbe:true)
                }
                let remaining = min(128,budget-cost-1)
                let base = callback.function.arrow ? callback.lexicalThis.receiver : receiver
                guard remaining > 0, let entry = preparation.callbackEntry,
                      case .returned(let value,let spent) = entry.run(in:self,closure:callback,receiver:base,
                                                                   arguments:inputs,budget:remaining),
                      !value.booleanValue(in:self) else { return nil }
                return cost + spent + (depth == 0 ? 0 : 1)
            }
            guard depth < 6,
                  forward.callPC+1 < body.code.count, case .finishReturn = body.code[forward.callPC+1],
                  forward.cost < budget-cost,
                  let next = forward.prepare(in:self,closure:callback,arguments:inputs,
                      receiver:callback.function.arrow ? callback.lexicalThis.receiver : receiver,into:&outputs) else { return nil }
            target = next.target
            receiver = next.receiver
            swap(&inputs,&outputs)
            cost += forward.cost
        }
        return nil
    }

    private func matchingFieldCost(_ condition: GuardedReturn.FieldCondition, base: Int) -> Int? {
        let site = condition.site
        switch heap.member(base,at:site,realm:activeRealm) ?? uncachedRegisterMember(base,key:site.key) {
        case .value(let value): return value.booleanValue(in:self) == condition.requiredTruth ? 0 : nil
        case .getter(let getter): return comparisonGetter(base,getter:getter) == condition.requiredTruth ? 6 : nil
        default: return nil
        }
    }

    // For a strict wrapper whose only use of rest is passing it on, the
    // callback cannot see the wrapper's locals. Keep its real frame and call
    // site for exceptions, stack traces, argument roots and caller inspection.
    // Only the truthy branch (or a pending poll) needs the lexical activation.
    private func enterVisitor(_ plan: CallbackPredicate, id: Int, wrapper: Closure,
                              receiver: Value, arguments: [Value]) -> Bool {
        guard plan.rest != nil, plan.callback < arguments.count, canEnterRegisterGetter,
              canForwardFreshRest(), !wrapper.function.arrow else { return false }
        let budget = min(instructionBudget,nextPoll)-steps
        var cost = plan.callCost
        var inputs: [Value] = [], outputs: [Value] = []
        guard cost < budget, plan.callArguments(.values(arguments),receiver:receiver,in:self,into:&inputs) else { return false }
        var target = arguments[plan.callback], base = Value.undefined
        // Only strict tail calls can discard a forwarder's activation. Resolve
        // all inputs before committing, leaving the original call untouched
        // if any read would invoke a getter, proxy or uninitialized binding.
        for _ in 0..<6 {
            guard case .object(let callee) = target, let fn = heap.directClosure(callee,realm:activeRealm),
                  fn.function.preparation.called, fn.function.parameters.simple,
                  !fn.function.asynchronous, !fn.function.generator, fn.function.body.strict,
                  fn.function.body.declarations.isEmpty, let layout = fn.function.body.activation else { return false }
            let thisValue = fn.function.arrow ? fn.lexicalThis.receiver : base
            if case .forwardingCall(let forward,_) = fn.function.body.code.first {
                guard forward.cost < budget-cost,
                      let call = forward.prepare(in:self,closure:fn,arguments:inputs,receiver:thisValue,into:&outputs) else { return false }
                cost += forward.cost
                target = call.target
                base = call.receiver
                swap(&inputs,&outputs)
                continue
            }
            steps += cost
            let visitor = Frame(realm:activeRealm,executable:wrapper.function.executable,
                              environment:wrapper.environment,receiver:receiver,calleeID:id,
                              variableEnvironment:wrapper.environment,parameterArguments:arguments,
                              pendingRest:true,callbackPostlude:plan.cost-plan.callCost,pc:plan.afterCall)
            let env = scopes.allocate(layout.scope(parent:fn.environment,hasWith:scopes[fn.environment].hasWith,arguments:inputs))
            var child = Frame(realm:activeRealm,executable:fn.function.executable,environment:env,
                              receiver:thisValue ?? .undefined,calleeID:callee,variableEnvironment:env,parameterArguments:inputs)
            child.binding = fn.function.arrow ? fn.lexicalThis : CallBinding(thisValue,function:callee,home:heap[callee].homeObject)
            let preparation = fn.function.preparation
            preparation.prepareRegisters(fn.function)
            if preparation.registerFunction?.hasEmptyEntry(at:0) == true { child.registerResumePC = 0 }
            swap(&frame,&child)
            callers.append(child)
            callers.append(visitor)
            return true
        }
        return false
    }

    private func resumeVisitor() throws {
        guard case .value(let result) = frame.stack.last else { throw InterpreterFault.invalidProgram }
        let cost = frame.callbackPostlude
        frame.callbackPostlude = 0
        if !result.booleanValue(in:self), cost < min(instructionBudget,nextPoll)-steps,
           !collectionDueAtDispatch {
            steps += cost
            try finish(.undefined)
            return
        }
        guard let layout = frame.program.activation, let id = frame.calleeID else { throw InterpreterFault.invalidProgram }
        let parent = frame.environment
        let env = scopes.allocate(layout.scope(parent:parent,hasWith:scopes[parent].hasWith,arguments:frame.parameterArguments))
        frame.environment = env
        frame.variableEnvironment = env
        frame.binding = CallBinding(frame.receiver,function:id,home:heap[id].homeObject)
    }

    private func invokeGuestFunction(_ id: Int, _ fn: Closure, receiver: Value, arguments: [Value], construct: Bool,
                                     actualTarget: Value, tail: Bool, canForward: Bool = true) throws {
        let target = Value.object(id)
        guard tail || callers.count < 1024 else { throw stackOverflow() }
        let preparation = fn.function.preparation
        if !(construct ? preparation.constructed : preparation.called) {
            if failNextCode {
                failNextCode = false
                throw GuestThrow(value:newError("Error",message:Units("Forced Failure".utf16)))
            }
            if construct { preparation.constructed = true } else { preparation.called = true }
        }
        let cls = heap.read(id) { $0.classDefinition }
        if let construction = fn.function.body.construction, !tail,
           construct ? actualTarget.same(target) : cls == nil,
           canEnterRegisterGetter, heap.collectionOptions.allocationsBetweenCollections == 0,
           let (instance,cost) = construction.run(in:self,closure:fn,id:id,arguments:arguments,
               construct:construct,budget:min(instructionBudget,nextPoll)-steps-1) {
            steps += cost
            push(instance)
            return
        }
        if !construct, cls == nil, callers.count < 1016, let predicate = fn.function.body.callbackPredicate,
           let cost = skippedCallbackCost(predicate,wrapper:fn,receiver:receiver,arguments:.values(arguments),
                                          budget:min(nextPoll,instructionBudget)-steps) {
            steps += cost
            push(.undefined)
            return
        }
        if !construct, !tail, cls == nil, let plan = fn.function.body.callbackPredicate,
           enterVisitor(plan,id:id,wrapper:fn,receiver:receiver,arguments:arguments) { return }
        if canForward, !construct, cls == nil, callers.count < 1018,
           case .forwardingCall(let plan,_) = fn.function.body.code.first,
           plan.cost < min(instructionBudget,nextPoll)-steps,
           !collectionDueAtDispatch,
           scopes.count < 249_999, heap.liveCount < heap.maximumLiveObjects,
           let call = plan.prepare(in:self,closure:fn,arguments:arguments,
                                   receiver:fn.function.arrow ? fn.lexicalThis.receiver : receiver),
           case .object(let callee) = call.target,
           let next = heap.directClosure(callee,realm:activeRealm), next.function.preparation.called, next.function.parameters.simple,
           !next.function.asynchronous, !next.function.generator,
           next.function.body.canEnterTailCallee {
            // The strict wrapper would replace its own frame at this call. Enter
            // the final activation with exactly its original caller. Limiting
            // native forwarding to one hop also bounds mutually recursive tails.
            steps += plan.cost
            try invokeGuestFunction(callee,next,receiver:call.receiver,arguments:call.arguments,
                                    construct:false,actualTarget:.undefined,tail:tail,canForward:false)
            return
        }
        if !construct, callers.count < 1018, cls == nil, !fn.function.arrow,
           let captured = fn.function.body.capturedNumberFunction,
           let result = callCapturedNumber(captured,environment:fn.environment) {
            push(result)
            return
        }
        if !construct, callers.count < 1018, cls == nil, let guarded = fn.function.body.guardedReturn,
           guarded.cost <= min(instructionBudget-steps,nextPoll-steps) {
            // A sloppy primitive receiver would be boxed on entry. Only
            // expose the receiver here when its original identity is known.
            let base = !fn.function.arrow && (fn.function.body.strict || objectID(receiver) != nil) ? receiver : nil
            if let value = guarded.call(arguments,receiver:base,in:self) {
                steps += guarded.cost
                push(value)
                return
            }
            if let condition = guarded.fieldCondition, arguments.indices.contains(condition.argument),
               case .object(let id) = arguments[condition.argument], reentries < callbackNestingLimit,
               !collectionDueAtDispatch,
               scopes.count < 249_998, heap.liveCount < heap.maximumLiveObjects,
               guarded.cost + 6 < min(nextPoll,instructionBudget) - steps,
               let cost = matchingFieldCost(condition,base:id) {
                steps += guarded.cost + cost
                push(condition.result)
                return
            }
        }
        if !construct, callers.count < 1018, cls == nil, !fn.function.arrow, let numeric = fn.function.body.numericObjectFunction {
            var budget = min(instructionBudget-steps,nextPoll-steps)
            if numeric.previousCost > budget, instructionBudget-steps > budget {
                // Check cancellation before a previously successful call that
                // straddles the next poll. The VM sweeps on the next dispatch.
                try pollNativeTraversal()
                budget = min(8192,instructionBudget-steps)
            }
            if let result = numeric.call(arguments,receiver:receiver,realm:self,closure:fn,budget:budget) {
                steps += result.cost
                push(result.value)
                return
            }
        }
        if !construct, callers.count < 1018, cls == nil, let scalar = fn.function.body.scalarFunction {
            var remaining = 256
            if let value = scalar.call(arguments,in:self,closure:fn,depth:0,remaining:&remaining) {
                let cost = 256 - remaining
                guard cost <= instructionBudget - steps else { throw Problem.limit("instruction budget") }
                steps += cost
                push(value)
                return
            }
        }
        if !construct, cls == nil, let local = fn.function.body.localDateFunction,
           let value = local.call(arguments,in:self,closure:fn) {
            guard local.cost <= instructionBudget - steps else { throw Problem.limit("instruction budget") }
            steps += local.cost
            push(value)
            return
        }
        var registerResume: RegisterFunction.Suspension?
        var enterWithEnvironment = false
        if canForward, !construct, !tail, cls == nil, callers.count < 1018,
           !collectionDueAtDispatch,
           scopes.count < 249_998, heap.liveCount < heap.maximumLiveObjects {
            preparation.prepareRegisters(fn.function)
            if preparation.registerFunction?.startsWithCapture == true {
                // A suspended register call already tried this path. Its
                // fallback needs the actual environment and arrow identity.
                if frame.registerCaller == nil, let plan = preparation.inlineCallback,
                   let spent = plan.run(in:self,arguments:.values(arguments),receiver:fn.function.arrow ? fn.lexicalThis.receiver : receiver,
                                        budget:min(4096,min(nextPoll,instructionBudget)-steps-1)) {
                    steps += spent
                    push(.undefined)
                    return
                }
                enterWithEnvironment = true
            } else if let program = preparation.registerFunction {
                let budget = min(4096,min(nextPoll,instructionBudget)-steps-1)
                if budget > 0 {
                    let base = fn.function.arrow ? fn.lexicalThis.receiver : receiver
                    switch program.run(in:self,closure:fn,receiver:base,arguments:arguments,budget:budget) {
                    case .returned(let value,let cost):
                        steps += cost
                        push(value)
                        return
                    case .resume(let state,let cost):
                        steps += cost
                        registerResume = state
                    case .untouched: break
                    }
                }
            }
        }
        let env: ScopeHandle
        if let layout = fn.function.body.activation {
            env = scopes.allocate(layout.scope(parent:fn.environment, hasWith:scopes[fn.environment].hasWith, arguments:arguments))
        } else { env = scope(fn.environment) }
        if cls != nil && !construct {
            let name = fn.function.name
            throw typeError("Cannot call a class constructor" + (name.isEmpty ? "" : " " + name) + " without |new|")
        }
        var thisValue = receiver
        if construct {
            guard fn.function.constructible else { throw Problem.js("TypeError") }
            if cls?.derived != true {
                let parent = try ordinaryConstructorPrototype(actualTarget)
                thisValue = allocate(HeapObject(prototype: parent))
            }
        } else if fn.function.arrow { thisValue = fn.lexicalThis.receiver ?? .undefined }
        else if !fn.function.body.strict {
            if receiver.same(.null) || receiver.same(.undefined) { thisValue = .object(global) }
            else if case .object = receiver {} else if case .constructor = receiver {} else {
                thisValue = box(receiver)
            }
        }
        var next = Frame(realm:activeRealm, executable:fn.function.executable, environment:env, receiver:thisValue,
                         variableEnvironment:env, constructed:construct ? thisValue : nil)
        swap(&frame,&next)
        if !tail { callers.append(consume next) }
        frame.calleeID = id
        frame.parameterArguments = arguments
        if fn.function.asynchronous && !fn.function.generator { frame.asyncPromise = objectID(newPromise()) }
        frame.binding = fn.function.arrow ? fn.lexicalThis : CallBinding(cls?.derived == true ? nil : thisValue,
            newTarget: actualTarget, function: id, home: heap[id].homeObject)
        if let cls, !cls.derived { try initializeElements(cls.instance, on: thisValue) }
        if let layout = fn.function.body.activation {
            if fn.function.body.forwardsRest { frame.pendingRest = true }
            else { layout.initializeRest(in:self,environment:env,arguments:arguments) }
            for declaration in fn.function.body.declarations {
                let value = function(declaration)
                scopes[env].values[declaration.name] = value
            }
        } else {
            let parameters = fn.function.parameters
            let names = parameters.names
            let parameterKind: BindingKind = parameters.hasExpression ? .mutable : .variable
            for name in names { scopes[env].kinds[name] = parameterKind }
            if !fn.function.arrow && fn.function.body.needsArgumentsObject && !names.contains("arguments") {
                scopes[env].kinds["arguments"] = parameterKind
                let list = argumentsObject(arguments, function: target, parameters: parameters, strict: frame.strict, scope: env)
                scopes[env].values["arguments"] = list
            } else if !fn.function.arrow, parameters.hasExpression, names.contains("arguments"),
                      parameters.items.contains(where: \.destructuresArguments) || parameters.rest?.destructuresArguments == true {
                // JSC exposes the implicit arguments object to closures and eval
                // while a destructured arguments parameter is still uninitialized.
                scopes[env].argumentsBeforeDestructuring = argumentsObject(arguments, function: target,
                    parameters: parameters, strict: frame.strict, scope: env)
            }
            if let prologue = parameters.prologue {
                try initializeParameters(prologue, arguments: arguments, enclosingVars: fn.variableEnvironment)
            } else {
                for (i, name) in names.enumerated() {
                    try store(.name(name, env), i < arguments.count ? arguments[i] : .undefined, initialize: true)
                }
            }
            if parameters.hasExpression {
                let bodyEnv = scope(env)
                for (name, kind) in fn.function.body.bindings where kind == .variable {
                    if let value = scopes[env].values[name] { scopes[bodyEnv].values[name] = value }
                }
                // A sloppy block function can create the body var binding even
                // when the body has no explicit var declaration.
                let argName = Units("arguments".utf16)
                let body = fn.function.body
                if !fn.function.arrow, !names.contains("arguments"), let original = scopes[env].values[argName],
                   !body.declarations.contains(where: { $0.name == "arguments" }),
                   body.bindings[argName] == .variable || body.bindings[argName] == nil && body.annexDeclarations.values.contains(argName) {
                    let cell = ArgumentCell(original)
                    scopes[env].values.mapParameter(argName,to:cell)
                    scopes[bodyEnv].values.mapParameter(argName,to:cell)
                }
                frame.environment = bodyEnv
                frame.variableEnvironment = bodyEnv
            }
            let excluded = fn.function.body.annexDeclarations.isEmpty ? Set<Units>() : Set(names.map { Units($0.utf16) })
            try instantiate(fn.function.body, globalScript: false, excludedFunctions: excluded)
        }
        if let state = registerResume { installRegisterState(state) }
        if enterWithEnvironment { frame.registerResumePC = 0 }
        if fn.function.generator {
            let prototype = try objectID(property(target, Units("prototype".utf16))) ?? prototypes[fn.function.asynchronous ? "%AsyncGeneratorPrototype%" : "%GeneratorPrototype%"]
            let id = heap.count
            let generator = allocate(HeapObject(prototype: prototype))
            frame.generatorID = id
            if fn.function.asynchronous { asyncGenerators[id] = AsyncGenerator(frame) }
            else { generators[id] = .suspended(frame, started: false) }
            guard let parent = callers.popLast() else { throw InterpreterFault.invalidProgram }
            frame = parent
            push(generator)
        }
    }

    func legacyFunctionProperty(_ name: String, receiver: Value) throws -> Value {
        guard case .object(let id) = receiver, let fn = heap[id].closure?.function,
              fn.constructible, !fn.body.strict else { throw typeError("'arguments', 'callee', and 'caller' cannot be accessed in this context.") }
        if name.contains(".set ") { return .undefined }

        func active(_ outer: [Frame], _ top: Frame) -> (Frame, Frame?)? {
            if top.calleeID == id { return (top, outer.last) }
            if let i = outer.lastIndex(where: { $0.calleeID == id }) {
                return (outer[i], i == 0 ? nil : outer[i-1])
            }
            return nil
        }
        var found = active(callers, frame)
        for (outer, top) in suspendedCallStacks.reversed() where found == nil { found = active(outer, top) }
        guard let (activation, caller) = found else { return .null }
        if name.hasSuffix("caller") {
            guard let caller, let callee = caller.calleeID, !caller.program.strict, caller.generatorID == nil && caller.asyncPromise == nil else { return .null }
            return objectValue(callee)
        }
        // JSC exposes a fresh copy of the original arguments on every read.
        return argumentsObject(activation.parameterArguments, function: receiver, parameters: Parameters(),
                               strict: !fn.parameters.simple, scope: activation.environment)
    }

    private func canTailCall(_ frame: Frame) -> Bool {
        // Only real cleanup and catch handlers need the caller's continuation.
        // A return inside finally supersedes the saved completion.
        frame.calleeID != nil && frame.constructed == nil && frame.program.tailCalls.contains(frame.pc - 1)
            && frame.handlers.allSatisfy {
                switch $0.action {
                case .resume, .cleanup(nil), .capture(nil): return true
                default: return false
                }
            }
    }

    var wasmCallSite: String {
        // Native Wasm traps report the caller that remains after proper tail
        // calls, including a strict arrow called with a spread argument list.
        var active = frame, index = callers.count
        while index > 0 && canTailCall(active) { index -= 1; active = callers[index] }
        let pc = active.pc-1
        guard active.program.code.indices.contains(pc), case .call = active.program.code[pc],
              let source = active.program.sourceAt[pc] else { return "" }
        return " (evaluating '" + String(decoding:source,as:UTF16.self) + "')"
    }

    func hasOrdinaryIndexedPrototypes(_ id: Int) -> Bool {
        heap.hasOrdinaryIndexedPrototypes(id)
    }

    private var callRedirectDepth = 0
    var canRedirectRegisterCall: Bool { callRedirectDepth < 32 }

    private static let iteratorNextKey = PropertyKey.string(Units("next".utf16))

    func ordinaryArrayIterator(_ id: Int) -> Iteration? {
        guard let prototype = prototypes["Array Iterator"], let array = prototypes["Array"],
              heap.read(id,{ $0.arrayLength != nil && $0.prototype == array && $0.proxy == nil &&
                  $0.specializedStorage == nil && $0.accessors.isEmpty && $0.values[.symbol(.wellKnown("iterator"))] == nil }),
              canForwardFreshRest() else { return nil }
        return Iteration(source:.arrayValues(array:id,prototype:prototype))
    }

    private func canForwardFreshRest() -> Bool {
        let realm = realmRecords[activeRealm]
        if let observed = realm.freshRestIterator, observed.values.valid, observed.next.valid { return true }
        guard let array = realm.prototypes["Array"], let iterator = realm.prototypes["Array Iterator"],
              case .value(let values) = heap.ordinaryDataLookup(array,.symbol(.wellKnown("iterator"))),
              values.same(builtin("Array.prototype.values")),
              case .value(let next) = heap.ordinaryDataLookup(iterator,Self.iteratorNextKey),
              next.same(builtin("ArrayIterator.prototype.next")) else { return false }
        realm.freshRestIterator = (heap.observe(array),heap.observe(iterator))
        return true
    }

    private func popArguments(_ count: Int) throws -> [Value] {
        if count < 0 {
            guard case .arguments(let collected) = try pop() else { throw InterpreterFault.invalidProgram }
            return collected
        }
        if count == 0 { return [] }
        if count == 1 { return [try popValue()] }
        if count == 2 {
            let second = try popValue()
            return [try popValue(), second]
        }
        var arguments: [Value] = []
        arguments.reserveCapacity(count)
        for _ in 0..<count { arguments.append(try popValue()) }
        arguments.reverse()
        return arguments
    }

    func callTargetDescription(_ target: Value) throws -> String {
        let kind: String
        if isCallable(target) { kind = "function" }
        else if case .object(let id) = target {
            let object = heap[id]
            if object.arrayLength != nil { kind = "Array" }
            else if object.regexp != nil { kind = "RegExp" }
            else if object.dateValue != nil { kind = "Date" }
            else if let value = object.boxed { kind = value.typeName.prefix(1).uppercased() + value.typeName.dropFirst() }
            else { kind = object.collection?.kind.rawValue ?? object.errorClass ?? "Object" }
        } else if case .symbol(let symbol) = target { kind = String(decoding:symbol.descriptiveString,as:UTF16.self) }
        else if case .string(let string) = target { kind = "\"" + String(decoding:string,as:UTF16.self) + "\"" }
        else { kind = String(decoding:try target.text(),as:UTF16.self) }
        return kind
    }

    private func call(_ count: Int, construct: Bool) throws {
        // prepareCall resolved the method and receiver before argument evaluation.
        // Numeric operations on a primitive string need no coercion callback.
        if !construct, (count == 1 || count == 2), frame.stack.count > count {
            let callee = frame.stack.count - count - 1
            if case .callee(.constructor(let method, _), .string(let text), _) = frame.stack[callee],
               case .value(.number(let start)) = frame.stack[callee + 1] {
                let result: Value?
                switch (method, count) {
                case ("String.prototype.charCodeAt", 1):
                    result = stringCodeUnit(text, at: start)
                case ("String.prototype.slice", 1):
                    result = .string(text.slice(from: start, to: nil))
                case ("String.prototype.slice", 2):
                    if case .value(.number(let end)) = frame.stack[callee + 2] {
                        result = .string(text.slice(from: start, to: end))
                    } else { result = nil }
                default: result = nil
                }
                if let result {
                    frame.stack.removeLast(count)
                    frame.stack[callee] = .value(result)
                    return
                }
            }
        }
        let args = try popArguments(count)
        guard case .callee(let target, let receiver, let direct) = try pop() else { throw InterpreterFault.invalidProgram }
        try callPrepared(target, receiver:receiver, arguments:args, construct:construct, direct:direct)
    }

    private func callPrepared(_ target: Value, receiver: Value, arguments args: [Value], construct: Bool, direct: Bool) throws {
        let invalidNew: Bool
        if construct, case .constructor(let name, _) = target, name == "Symbol" || name == "BigInt" {
            invalidNew = true
        } else { invalidNew = construct && !isConstructor(target) }
        if invalidNew, let span = frame.program.sourceAt[frame.pc-1] {
            let kind = try callTargetDescription(target)
            let owner = activeRealm
            var origin = target
            while case .object(let id) = origin, let bound = heap[id].bound { origin = bound.target }
            if case .constructor(_,let realm) = origin { activeRealm = realm }
            defer { activeRealm = owner }
            throw typeError(kind + " is not a constructor (evaluating '" + String(decoding:span,as:UTF16.self) + "')")
        }
        if (target.same(.undefined) || target.same(.null)), let span = frame.program.sourceAt[frame.pc-1] {
            let expression = String(decoding:span,as:UTF16.self)
            let kind = target.same(.null) ? "null" : "undefined"
            if let part = frame.program.calleeAt[frame.pc-1] {
                let name = String(decoding:part,as:UTF16.self)
                throw GuestThrow(value:newError("TypeError",message:Units("\(name) is not a function. (In '\(expression)', '\(name)' is \(kind))".utf16)))
            }
        }
        let tail = !direct && !callers.isEmpty && canTailCall(frame)
        if !construct, case .object(let id) = target, let fn = heap.read(id, { object -> Closure? in
            guard object.realmID == activeRealm, object.proxy == nil, object.bound == nil,
                  object.nativeClosure == nil, !object.masqueradesAsUndefined else { return nil }
            return object.closure
        }) {
            try invokeGuestFunction(id, fn, receiver:receiver, arguments:args, construct:false, actualTarget:.undefined, tail:tail)
            return
        }
        try invoke(target, receiver: receiver, arguments: args, construct: construct, directEval: direct, tail: tail)
    }

    private func finish(_ result: Value) throws {
        var value = result
        if let id = frame.asyncPromise {
            try resolvePromise(id, result)
            value = .object(id)
        }
        if let id = frame.generatorID {
            if let gen = asyncGenerators[id] {
                gen.state = .completed
                try completeRequest(gen, value: result)
            } else {
                generators[id] = .completed
                value = iteratorResult(result, done: true)
            }
        }
        if let constructed = frame.constructed, objectID(result) == nil {
            if let binding = frame.binding, let f = binding.function, heap[f].classDefinition?.derived == true {
                guard result.same(.undefined) else {
                    let name = heap[f].closure?.function.name ?? ""
                    throw typeError("Cannot return a non-object type in the constructor of a derived class" + (name.isEmpty ? "" : " " + name) + ".")
                }
                value = try binding.thisValue(in:self)
            } else { value = constructed }
        }
        guard let parent = callers.popLast() else { throw InterpreterFault.invalidProgram }
        frame = parent
        deliverReturn(value)
    }

    private func deliverReturn(_ value: Value) {
        if frame.pc == frame.registerResumePC, frame.stack.isEmpty,
           frame.registerCaller?.acceptReturn(value) == true { return }
        push(value)
    }

    private func enterFinalizer(_ h: Handler, at pc: Int, pending: Completion) {
        frame.handlers.append(Handler(action: .resume(pending), environment: h.environment, height: h.height, resources:h.resources))
        frame.environment = h.environment
        frame.pc = pc
        frame.completion = .undefined
    }

    private func unwind(_ completion: Completion, stoppingAt depth: Int = 0) throws -> Bool {
        while frame.handlers.count > depth, let h = frame.handlers.popLast() {
            guard h.height <= frame.stack.count else { throw InterpreterFault.invalidProgram }
            frame.stack.removeLast(frame.stack.count - h.height)
            if case .closeIterator(let it) = h.action {
                if case .thrown = completion {
                    do { try close(it) } catch is GuestThrow {} catch Problem.js {}
                } else { try close(it) }
            }
            if case .cleanup(let pc?) = h.action {
                enterFinalizer(h, at: pc, pending: completion)
                return true
            }
            if case .capture(let pc?) = h.action, case .thrown(let v) = completion {
                frame.environment = h.environment
                frame.pc = pc
                frame.completion = .undefined
                push(v)
                return true
            }
        }
        return false
    }

    private func resume(_ pending: Completion) throws {
        switch pending {
        case .normal(let v, let next): frame.completion = v; frame.pc = next
        case .returned(let v):
            if try !unwind(pending) { try finish(v) }
        case .thrown(let v): throw GuestThrow(value: v)
        case .jump(let pc, let env, let depth, let value):
            if try !unwind(pending, stoppingAt: depth) {
                frame.environment = env
                frame.pc = pc
                frame.completion = value
            }
        }
    }

    // An injected return may run an iterator's cleanup before the next VM step.
    private func resumeReturning(_ value: Value) throws {
        do { try resume(.returned(value)) }
        catch let thrown as GuestThrow { if try !handle(thrown.value) { throw thrown } }
        catch Problem.js(let name, let detail) {
            if try !handle(newError(name,detail:detail)) { throw Problem.js(name,detail) }
        }
    }

    private func handle(_ value: Value) throws -> Bool {
        while true {
            activeRealm = frame.realm
            if try unwind(.thrown(value)) { return true }
            if let id = frame.asyncPromise {
                settle(id, PromiseOutcome(value: value, rejected: true))
                guard let parent = callers.popLast() else { throw InterpreterFault.invalidProgram }
                frame = parent
                push(.object(id))
                return true
            }
            if let id = frame.generatorID {
                if let gen = asyncGenerators[id] {
                    gen.state = .completed
                    try completeRequest(gen, value: value, rejected: true)
                    guard let parent = callers.popLast() else { throw InterpreterFault.invalidProgram }
                    frame = parent
                    return true
                }
                generators[id] = .completed
            }
            guard let parent = callers.popLast() else { return false }
            frame = parent
        }
    }

    // Each realm shares the immutable results of typeof. A callable proxy
    // keeps its type after revocation. HTMLDDA is undefined only in its realm.
    private struct TypeNames {
        let undefined = Value.string(Units("undefined".utf16))
        let object = Value.string(Units("object".utf16))
        let function = Value.string(Units("function".utf16))
        let boolean = Value.string(Units("boolean".utf16))
        let number = Value.string(Units("number".utf16))
        let string = Value.string(Units("string".utf16))
        let symbol = Value.string(Units("symbol".utf16))
        let bigint = Value.string(Units("bigint".utf16))
    }
    // Return only ordinary tags. A @@toStringTag anywhere on the
    // prototype chain may supply a custom string or invoke a getter.
    private let ordinaryObjectTag = Value.string(Units("[object Object]".utf16))
    private let ordinaryArrayTag = Value.string(Units("[object Array]".utf16))

    func ordinaryTag(_ id: Int) -> Value? {
        let tag = heap.read(id) { obj -> Value? in
            guard obj.builtins == nil, obj.specializedStorage == nil, obj.proxy == nil, obj.view == nil,
                  obj.argumentMap == nil, obj.classDefinition == nil, obj.nativeClosure == nil,
                  obj.closure == nil, !obj.masqueradesAsUndefined,
                  id != realmRecords[obj.realmID].prototypes["Function"] else { return nil }
            return obj.arrayLength == nil ? ordinaryObjectTag : ordinaryArrayTag
        }
        guard let tag else { return nil }
        let key = PropertyKey.symbol(.wellKnown("toStringTag"))
        var cursor: Int? = id
        while let current = cursor {
            guard case .parent(let next) = heap.ordinaryDataLookup(current,key) else { return nil }
            cursor = next
        }
        return tag
    }

    private let typeNames = TypeNames()

    func typeOf(_ value: Value) -> Value {
        switch value {
        case .undefined: return typeNames.undefined
        case .null: return typeNames.object
        case .constructor: return typeNames.function
        case .bool: return typeNames.boolean
        case .number: return typeNames.number
        case .string: return typeNames.string
        case .symbol: return typeNames.symbol
        case .bigint: return typeNames.bigint
        case .object:
            if value.masqueradesAsUndefined(in:self) { return typeNames.undefined }
            return isCallable(value) ? typeNames.function : typeNames.object
        }
    }

    func isCallable(_ value: Value) -> Bool {
        switch value {
        case .constructor: true
        case .object(let id):
            heap.read(id) { object in
                object.masqueradesAsUndefined || object.proxy?.callable == true || object.nativeClosure != nil ||
                    object.closure != nil || object.bound != nil || id == realmRecords[object.realmID].prototypes["Function"]
            }
        default: false
        }
    }

    // Both fused instructions leave the original read/prepare at its branch target.
    private func resolvedIdentifier(_ name: String, key: Units, site: GlobalName? = nil) throws -> (value: Value, receiver: Value) {
        var env: ScopeHandle? = frame.environment
        if let site, frame.environment == frame.variableEnvironment,
           let value = scopes.readOuter(site.outer,from:frame.environment,in:self) {
            frame.pc += 1
            return (value,.undefined)
        }
        if let cached = site?.cached, case .local(let start) = frame.environment,
           cached.origin === start, cached.realm === realmRecords[activeRealm], cached.bindings.valid, cached.properties.valid,
           let value = heap.read(global, { $0.values[globalSlot:cached.slot] }) {
            frame.pc += 1
            return (value, .undefined)
        }
        func globalData() -> Value? {
            // The walk reached the global object without crossing a with
            // environment. Remember the location, and reread its live value.
            if let site, case .local(let start) = frame.environment,
               let slot = rememberGlobalSlot(site, realm:realmRecords[activeRealm], origin:start) {
                return heap.read(global) { $0.values[globalSlot:slot] }
            }
            return heap.read(global) { $0.accessors[key] == nil ? $0.values[key] : nil }
        }
        while let id = env {
            let record = scopes[id]
            if record.withBase != nil { break }
            if let kind = record.kinds[key] {
                if id == rootScope && kind == .variable {
                    frame.pc += 1
                    if let value = globalData() { return (value, .undefined) }
                    return (try property(.object(global),key), .undefined)
                }
                if let value = record.values[key], record.imports[key] == nil {
                    frame.pc += 1
                    return (value, .undefined)
                }
                break
            }
            env = record.parent
        }
        if env == nil, let value = globalData() {
            frame.pc += 1
            return (value, .undefined)
        }
        let reference = try identifierReference(name, key:key, startingAt:env)
        frame.pc += 1
        let receiver: Value = if case .objectBinding(let object, _) = reference { object } else { .undefined }
        return (try read(reference), receiver)
    }

    private func globalSlot(_ site: GlobalName, writing: Bool = false) -> Int? {
        let realm = realmRecords[activeRealm]
        guard frame.environment == realm.scope else { return nil }
        if let cached = site.cached, cached.realm === realm, cached.bindings.valid, cached.properties.valid {
            return !writing || cached.writable ? cached.slot : nil
        }
        let kind = scopes[realm.scope].kinds[site.key]
        guard kind == nil || kind == .variable,
              let slot = rememberGlobalSlot(site, realm:realm, origin:nil) else { return nil }
        return !writing || site.cached?.writable == true ? slot : nil
    }

    private func rememberGlobalSlot(_ site: GlobalName, realm: RealmRecord, origin: ScopeSlot?) -> Int? {
        heap.read(realm.global) { object in
            let key = site.key
            guard object.accessors[key] == nil, let (slot, properties) = object.values.globalSlot(key) else { return nil }
            site.cached = GlobalName.Resolution(realm:realm, origin:origin, slot:slot, writable:!object.readOnly.contains(key),
                                                bindings:scopes.shapeWatch.observe(), properties:properties)
            return slot
        }
    }

    private func canChargeSwitch(_ cost: Int) -> Bool {
        // The dispatch itself already consumed one instruction.
        let remaining = cost - 1
        guard remaining <= instructionBudget - steps else { return false }
        let lastStep = steps + remaining
        if lastStep < nextPoll { return true }

        // These case labels cannot allocate guest objects or run guest code.
        // An idle poll can advance at the same step as in ordinary dispatch.
        // Use ordinary dispatch when collection or host callbacks can run.
        guard browserTerminationRequested == nil, shellDeadline == nil,
              !heap.collectionOptions.continuous, !heap.collectionRequested,
              heap.count < heap.nextCollection, !heap.packedCollectionDue,
              nextPoll <= Int.max - 8192, lastStep - nextPoll < 8192 else { return false }
        nextPoll += 8192
        return true
    }

    private func step(_ opInstruction: Instruction) throws {
        switch opInstruction {
        case .resetBlockLocals(let slots):
            scopes[frame.environment].layoutWatch?.invalidate()
            scopes[frame.environment].values.clear(slots)
        case .forwardRestArguments(let slot, let skip, let original):
            guard frame.pendingRest else { try step(original); return }
            let tail = frame.parameterArguments.dropFirst(skip)
            if steps < min(instructionBudget,nextPoll) - 1,
               frame.environment == frame.variableEnvironment,
               case .arguments(let preceding) = frame.stack.last,
               tail.count <= 100_000 - preceding.count, canForwardFreshRest() {
                guard case .arguments(var collected) = try pop() else { throw InterpreterFault.invalidProgram }
                collected.append(contentsOf:tail)
                frame.stack.append(.arguments(collected))
                frame.pc += 2
                steps += 1
            } else {
                // A custom iterator can expose its receiver. Materialize once
                // so all subsequent spreads use the very same array.
                let rest = makeArray(Array(tail))
                scopes[frame.variableEnvironment].values[slot:slot] = rest
                frame.pendingRest = false
                try step(original)
            }
        case .forwardingCall(let plan, let original):
            let receiver: Value? = if let binding = frame.binding { binding.receiver } else { frame.receiver }
            guard frame.environment == frame.variableEnvironment, plan.cost-1 < min(instructionBudget,nextPoll)-steps,
                  let prepared = plan.prepare(in:self,environment:frame.environment,receiver:receiver) else {
                try step(original)
                return
            }
            // Keep the real call instruction as the origin for exceptions and tail calls.
            frame.pc = plan.callPC + 1
            steps += plan.cost - 1
            try callPrepared(prepared.target,receiver:prepared.receiver,arguments:prepared.arguments,
                             construct:false,direct:false)
        case .dispatchSwitch(let table):
            guard let operand = frame.stack.last else { throw InterpreterFault.invalidProgram }
            if case .value(let value) = operand,
               let target = table.lookup(value,in:self,from:frame.environment,
                                         enclosing:frame.calleeID.flatMap { heap.read($0) { $0.closure?.environment } } ?? frame.environment),
               canChargeSwitch(target.cost) {
                frame.stack.removeLast()
                frame.pc += target.offset - 1
                steps += target.cost - 1
                if frame.stack.isEmpty, frame.environment == frame.variableEnvironment,
                   frame.program.code.count > 1024, frame.handlers.isEmpty,
                   frame.constructed == nil, frame.asyncPromise == nil, frame.generatorID == nil,
                   let id = frame.calleeID, let fn = heap.read(id,{ $0.closure }) {
                    let prep = fn.function.preparation
                    prep.prepareRegisters(fn.function)
                    if prep.registerFunction?.hasEmptyEntry(at:frame.pc) == true {
                        frame.registerResumePC = frame.pc
                    }
                }
            } else { frame.stack.append(operand) }
        case .numericBlock(let block, let original):
            let env = frame.environment
            // Keep the safepoint delay bounded even when calls are inlined.
            let available = min(4096,instructionBudget - steps + 1)
            if env == frame.variableEnvironment, callers.count < 1018,
               let plan = block.evaluate(in:self, environment:env, values:scopes[env].values,
                                         registers:&blockRegisters, budget:available) {
                for write in plan.writes { scopes[env].values[slot:write.slot] = .number(blockRegisters[write.register]) }
                if let r = plan.completion { frame.completion = .number(blockRegisters[r]) }
                frame.pc = block.end
                steps += plan.cost - 1
            } else { try step(original) }
        case .regex(let re): push(makeRegExp(re))
        case .push(let v): push(v)
        case .argumentCount:
            frame.pc += 4
            push(.number(Double(frame.parameterArguments.count)))
        case .shellBuiltinValue(let name, let fallback):
            var scope: ScopeHandle? = frame.environment
            while let id = scope {
                if let value = scopes[id].values[name] { push(value); return }
                scope = scopes[id].parent
            }
            push(fallback)
        case .name(let s): frame.stack.append(try identifierReference(s))
        case .bindingReference(let name, let site):
            if let slot = site.writableLocalSlot, frame.environment == frame.variableEnvironment,
               scopes[frame.environment].values[slot:slot] != nil {
                frame.stack.append(.name(name, frame.environment, site))
            } else if site.writableLocalSlot == nil, globalSlot(site) != nil {
                frame.stack.append(.name(name, rootScope, site))
            } else { frame.stack.append(try identifierReference(name, key:site.key, startingAt:frame.environment)) }
        case .readIdentifier(let name, let site):
            if let slot = globalSlot(site), let value = heap[global].values[globalSlot:slot] {
                frame.pc += 1
                push(value)
            } else { push(try resolvedIdentifier(name, key:site.key, site:site).value) }
        case .localValue(let name, let key, let slot):
            if frame.environment == frame.variableEnvironment, let value = scopes[frame.environment].values[slot:slot] {
                frame.pc += 1
                push(value)
            } else { push(try resolvedIdentifier(name,key:key).value) }
        case .identifierCallee(let name, let site, let slot):
            if let index = globalSlot(site), let value = heap[global].values[globalSlot:index] {
                frame.pc += 1
                frame.stack.append(.callee(value,.undefined,directEval:name == "eval"))
                return
            }
            let key = site.key
            if let slot, frame.environment == frame.variableEnvironment, let value = scopes[frame.environment].values[slot:slot] {
                frame.pc += 1
                frame.stack.append(.callee(value,.undefined,directEval:name == "eval"))
                return
            }
            let binding = try resolvedIdentifier(name, key:key, site:site)
            frame.stack.append(.callee(binding.value, binding.receiver, directEval:name == "eval"))
        case .updateIdentifier(let name, let site, let delta, let prefix, let slot):
            if let index = globalSlot(site, writing: true), case .number(let n) = heap[global].values[globalSlot:index] {
                let next = Value.number(n + Double(delta))
                heap.update(global) { $0.values[globalSlot:index] = next }
                frame.pc += 1
                push(prefix ? next : .number(n))
                return
            }
            let key = site.key
            if let slot, frame.environment == frame.variableEnvironment,
               case .number(let n) = scopes[frame.environment].values[slot:slot] {
                let next = Value.number(n + Double(delta))
                scopes[frame.environment].values[slot:slot] = next
                frame.pc += 1
                push(prefix ? next : .number(n))
                return
            }
            // Only ordinary numeric bindings can bypass ToNumeric and PutValue.
            // All other references keep the original update instruction.
            var env: ScopeHandle? = frame.environment
            while let id = env, scopes[id].withBase == nil {
                if let kind = scopes[id].kinds[key] {
                    guard kind == .variable || kind == .mutable, scopes[id].imports[key] == nil else { break }
                    let globalVar = id == rootScope && kind == .variable
                    let previous: Value?
                    if globalVar {
                        guard heap[global].accessors[key] == nil, !heap[global].readOnly.contains(key) else { break }
                        previous = heap[global].values[key]
                    } else { previous = scopes[id].values[key] }
                    guard case .number(let n) = previous else { break }
                    let next = Value.number(n + Double(delta))
                    if globalVar { heap[global].values[key] = next }
                    else { scopes[id].values[key] = next }
                    frame.pc += 1
                    push(prefix ? next : .number(n))
                    return
                }
                env = scopes[id].parent
            }
            frame.stack.append(try identifierReference(name,key:key,startingAt:env))
        case .arithmetic(let op):
            let rhs = try popValue(), lhs = try popValue()
            if case .number(let a) = lhs, case .number(let b) = rhs { push(op.evaluate(a,b)) }
            else { push(try applyBinary(op.rawValue,lhs,rhs)) }
        case .memberValue(let key, let callee):
            let memberPC = frame.pc
            frame.pc += 1
            let base = try popValue()
            frame.pc += 1
            guard !base.same(.null), !base.same(.undefined) else {
                throw nullPropertyError(base, frame.program.sourceAt[memberPC])
            }
            let value = try readMember(base,key:key,pc:memberPC-1)
            if callee { frame.stack.append(.callee(value,base,directEval:false)) }
            else { push(value) }
        case .fieldName:
            guard let id = frame.calleeID, let name = heap[id].closure?.function.fieldName else { throw InterpreterFault.invalidProgram }
            push(.string(name))
        case .invalidCallTarget: throw Problem.js("ReferenceError")
        case .thisValue: push(try thisValue())
        case .awaitValue: try suspendAsync(popValue())
        case .yieldValue:
            let value = try popValue()
            if let id = frame.generatorID, let gen = asyncGenerators[id] { try awaitGenerator(value, yield: true, id: id, gen: gen) }
            else { try suspendGenerator(iteratorResult(value, done: false)) }
        case .yieldDelegate: try delegateYield()
        case .startAsyncDelegate:
            frame.delegate = try asyncIteration(popValue())
            frame.delegateInput = nil
        case .callAsyncDelegate: try callAsyncDelegate()
        case .receiveAsyncDelegate(let again): try receiveAsyncDelegate(again: again)
        case .newTarget: push(frame.binding?.newTarget ?? .undefined)
        case .read: push(try popValue())
        case .readForUpdate:
            let ref = try readWriteReference(pop())
            frame.stack.append(ref)
            push(try read(ref))
        case .duplicate:
            guard let v = frame.stack.last else { throw InterpreterFault.invalidProgram }
            frame.stack.append(v)
        case .swap:
            let second = try pop(), first = try pop()
            frame.stack.append(second); frame.stack.append(first)
        case .storeName(let name, let site):
            if let slot = site.writableLocalSlot, frame.environment == frame.variableEnvironment,
               scopes[frame.environment].values[slot:slot] != nil, case .value(let value) = frame.stack.last {
                frame.stack.removeLast()
                scopes[frame.environment].values[slot:slot] = value
            } else if case .value(let value) = frame.stack.last, let index = globalSlot(site, writing: true) {
                frame.stack.removeLast()
                heap.update(global) { $0.values[globalSlot:index] = value }
            } else { try store(identifierReference(name, key:site.key, startingAt:frame.environment), popValue()) }
        case .discard: _ = try pop()
        case .clearCompletion: frame.completion = .undefined
        case .complete: frame.completion = try popValue()
        case .argumentList(let count):
            let args = try popArguments(count)
            frame.stack.append(.arguments(args))
        case .privateProperty(let name):
            let base = try popValue(), key = try privateName(name)
            frame.stack.append(.privateMember(base,key,frame.program.sourceAt[frame.pc-1]))
        case .privateIn(let name):
            let value = try popValue(), key = try privateName(name)
            guard let id = objectID(value) else {
                if scopes[key.environment].privateNames[name] == .staticMethod {
                    throw typeError("Cannot access static private method or accessor of a non-Object")
                }
                throw try typeError(callTargetDescription(value) + " is not an Object.")
            }
            push(.bool(heap[id].privateElements[key] != nil))
        case .superBase(let checkThis):
            guard let home = frame.binding?.home else { throw Problem.js("ReferenceError") }
            if checkThis { _ = try thisValue() }
            push(try reflect("Reflect.getPrototypeOf", [objectValue(home)]))
        case .superProperty:
            let key = try popValue(), base = try popValue()
            frame.stack.append(.superMember(base, key))
        case .prepareSuper: push(try superConstructor())
        case .superCall(let count):
            let args = try popArguments(count)
            try callSuper(popValue(), args)
        case .forwardSuper:
            guard let args = scopes[frame.variableEnvironment].values["arguments"] else { throw InterpreterFault.invalidProgram }
            try callSuper(superConstructor(), arrayValues(args))
        case .bindSuper:
            guard let binding = frame.binding, let fn = binding.function, let cls = heap[fn].classDefinition else { throw InterpreterFault.invalidProgram }
            let result = try popValue()
            guard binding.receiver == nil else {
                throw GuestThrow(value:newError("ReferenceError",message:Units("'super()' can't be called more than once in a constructor.".utf16)))
            }
            binding.receiver = result
            try initializeElements(cls.instance, on:result, superSource:frame.program.sourceAt[frame.pc-2].map { String(decoding:$0,as:UTF16.self) } ?? "super(...args)")
            push(result)
        case .computedKey: push(try propertyKey(popValue()).value)
        case .indexedValue:
            let key = try popValue(), base = try popValue(), pc = frame.pc - 1
            frame.pc += 1
            push(try indexedRead(base,key,source:frame.program.sourceAt[pc]))
        case .indexedReadForUpdate:
            let key = try popValue(), base = try popValue(), pc = frame.pc - 1
            frame.pc += 1
            if case .object(let id) = base, case .number(let n) = key, let i = UInt32(exactly:n), i < UInt32.max,
               let value = heap.indexedValue(id, at:Int(i)) {
                // Keep the receiver and key across the RHS, never the storage slot.
                frame.stack.append(.property(base,key,nil))
                push(value)
            } else {
                let ref = try readWriteReference(.property(base,key,frame.program.sourceAt[pc]))
                frame.stack.append(ref)
                push(try read(ref))
            }
        case .property:
            let key = try popValue(), base = try popValue()
            frame.stack.append(.property(base, key, frame.program.sourceAt[frame.pc-1]))
        case .prepareCall:
            let ref = try pop()
            let receiver: Value
            switch ref {
            case .property(let base, _, _), .privateMember(let base, _, _), .objectBinding(let base, _): receiver = base
            case .superMember: receiver = try thisValue()
            default: receiver = .undefined
            }
            let target = try read(ref)
            let direct: Bool
            switch ref {
            case .name("eval", _, _), .objectBinding(_, "eval"): direct = true
            default: direct = false
            }
            frame.stack.append(.callee(target, receiver, directEval: direct))
        case .closure(let code): push(function(code, namedExpression: true))
        case .call(let count, let construct):
            if frame.pendingRegisterCall {
                guard !construct, let state = frame.registerCaller, state.pc == frame.pc-1,
                      let call = state.callArguments(count) else { throw InterpreterFault.invalidProgram }
                frame.pendingRegisterCall = false
                try callPrepared(call.target,receiver:call.receiver,arguments:call.arguments,construct:false,direct:false)
            } else {
                try call(count, construct:construct)
            }
        case .finishReturn: try resume(.returned(popValue()))
        case .assign:
            let v = try popValue()
            try store(pop(), v)
            push(v)
        case .initialize(let name):
            let environment = frame.environment
            if environment == frame.variableEnvironment, environment != rootScope,
               let layout = frame.program.activation, let slot = layout.slots[Units(name.utf16)],
               let expected = layout.initialValues.layout, scopes[environment].values.layout === expected,
               scopes[environment].imports.isEmpty, name != "arguments" {
                let value = try popValue()
                scopes[environment].layoutWatch?.invalidate()
                scopes[environment].values[slot:slot] = value
            } else {
                try store(identifierReference(name), popValue(), initialize:true)
            }
        case .jump(let dest):
            if dest < frame.pc, frame.generatorID != nil, frame.program.generatorLoopEligible,
               frame.stack.isEmpty, frame.handlers.isEmpty, frame.environment == frame.variableEnvironment,
               let id = frame.calleeID, let fn = heap.read(id,{ $0.closure }) {
                let prep = fn.function.preparation
                prep.prepareGeneratorLoop(fn.function)
                if prep.generatorLoop?.hasEmptyEntry(at:dest) == true { frame.registerResumePC = dest }
            }
            frame.pc = dest
        case .jumpIfFalse(let dest): if !(try popValue().booleanValue(in:self)) { frame.pc = dest }
        case .fillLoop(let loop): frame.pc = fillLoop(loop) ? loop.test : loop.body
        case .codeUnitAppendLoop(let loop):
            let env = frame.environment
            if env == frame.variableEnvironment, frame.handlers.isEmpty, callers.count < 1018,
               let batch = loop.run(in:self,environment:env,budget:min(instructionBudget-steps,nextPoll-steps)) {
                steps += batch.cost
                if let completion = batch.completion { frame.completion = completion }
                frame.pc = loop.test
            } else { frame.pc = loop.body }
        case .typedDotLoop(let loop):
            let env = frame.environment
            if env == frame.variableEnvironment, frame.handlers.isEmpty,
               let batch = loop.run(in:self,environment:env,budget:min(instructionBudget-steps,nextPoll-steps)) {
                scopes[env].values[slot:loop.accumulator] = .number(batch.sum)
                scopes[env].values[slot:loop.counter] = .number(Double(batch.index))
                frame.completion = .number(Double(batch.index))
                steps += batch.cost
                frame.pc = batch.next
            } else { frame.pc = loop.body }
        case .primitiveLoop(let loop):
            let env = frame.environment
            if env == frame.variableEnvironment, callers.count < 1018, frame.handlers.isEmpty,
               let batch = loop.run(in:self,environment:env,budget:min(instructionBudget-steps,nextPoll-steps)) {
                for (slot,value) in batch.writes { scopes[env].values[slot:slot] = value }
                if let value = batch.completion { frame.completion = value }
                steps += batch.cost
                // Poll at the next bytecode boundary when another full iteration
                // would cross the safepoint. The hard instruction limit still applies.
                if batch.poll && nextPoll < instructionBudget { nextPoll = steps + 1 }
                frame.pc = batch.next
            } else { frame.pc = loop.body }
        case .packedDotLoop(let loop):
            let env = frame.environment
            if env == frame.variableEnvironment, frame.handlers.isEmpty,
               let result = loop.run(in:self,environment:env,budget:min(instructionBudget-steps,nextPoll-steps)) {
                scopes[env].values[slot:loop.counter] = .number(Double(loop.count))
                frame.completion = .number(result)
                steps += loop.cost
                frame.pc = loop.test
            } else { frame.pc = loop.body }
        case .indexedNumericLoop(let loop):
            let env = frame.environment
            if env == frame.variableEnvironment,
               let result = loop.run(in:self, environment:env, budget:min(instructionBudget-steps,nextPoll-steps)) {
                scopes[env].values[slot:result.counterSlot] = .number(result.counter)
                frame.completion = .number(result.completion)
                steps += result.cost
                frame.pc = loop.test
            } else { frame.pc = loop.body }
        case .templateObject(let site): push(try templateObject(site))
        case .dynamicImport(let deferred):
            let options = try popValue(), specifier = try popValue()
            push(try dynamicImport(specifier, options: options, origin: frame.program.origin, deferred: deferred))
        case .importMeta: push(try moduleMeta(frame.program.origin))
        case .raise: throw try GuestThrow(value: popValue())
        case .appendArgument, .spreadArray, .spreadObject, .array, .arrayElement, .beginClass,
             .classElement, .finishClass, .object, .defineProperty: try stepLiteral(opInstruction)
        case .branch, .optionalBase, .shortCircuit, .logicalAssignment, .enterBlock, .simpleCatch,
             .annexCopy, .enterWith, .enter, .nextIteration, .leave, .saveHandler,
             .saveFinally, .runFinally, .resumeFinally, .removeHandler, .freshIteration, .closeIteration,
             .iterate, .iterateAsync, .asyncNext, .asyncStep, .asyncClose, .requireIteratorObject,
             .saveIterationResource, .addResource, .disposeResources, .closeError, .advanceIterator: try stepControl(opInstruction)
        case .parameter, .skipDefault, .patternNext, .patternObject, .patternKey, .patternProperty: try stepPattern(opInstruction)
        case .update, .unary, .binary: try stepOperator(opInstruction)
        }
    }

    private func stepLiteral(_ opInstruction: Instruction) throws {
        switch opInstruction {
        case .appendArgument(let spread):
            let v = try popValue()
            guard case .arguments(var args) = try pop() else { throw InterpreterFault.invalidProgram }
            if spread {
                if let items = packedSpread(v) {
                    guard items.isEmpty || items.count <= 100_000 - args.count else { throw Problem.limit("argument count") }
                    args.append(contentsOf:items)
                } else {
                    let iterator = try iteration(v, keys:false, spread:true)
                    while let item = try next(iterator) {
                        guard args.count < 100_000 else { throw Problem.limit("argument count") }
                        args.append(item)
                    }
                }
            } else { args.append(v) }
            frame.stack.append(.arguments(args))
        case .spreadArray:
            let source = try popValue()
            guard case .value(.object(let id)) = frame.stack.last else { throw InterpreterFault.invalidProgram }
            if let length = heap[id].arrayLength, let items = packedSpread(source) {
                if items.isEmpty { return }
                guard items.count <= 100_000 - Int(length) else { throw Problem.limit("array spread length") }
                if heap[id].values.appendLiteralElements(items,at:length) {
                    let n = length + UInt32(items.count)
                    heap[id].values["length"] = .number(Double(n))
                    heap[id].arrayLength = n
                } else {
                    for (index,item) in items.enumerated() { try createDataProperty(id,indexedKey(Int(length)+index),item) }
                }
                return
            }
            let iterator = try iteration(source, keys:false, spread:true)
            while let v = try next(iterator) {
                guard let length = heap[id].arrayLength, length < 100_000 else { throw Problem.limit("array spread length") }
                try createDataProperty(id, indexedKey(Int(length)), v)
            }
        case .spreadObject:
            let value = try popValue()
            guard case .value(.object(let target)) = frame.stack.last else { throw InterpreterFault.invalidProgram }
            if let id = objectID(value) {
                for key in try ownPropertyKeys(id) where try ownEnumerable(id, key) {
                    try createDataProperty(target, key, property(value, key))
                }
            } else if case .string(let units) = value {
                for (i, unit) in units.enumerated() { try createDataProperty(target, Units(String(i).utf16), .string([unit])) }
            }
        case .array: push(makeArray([]))
        case .arrayElement(let present):
            let element = present ? try popValue() : .undefined
            guard case .value(.object(let id)) = frame.stack.last else { throw InterpreterFault.invalidProgram }
            if present, heap.appendLiteralElement(id,element) { return }
            guard let n = heap[id].arrayLength else { throw InterpreterFault.invalidProgram }
            if present { try createDataProperty(id, Units(String(n).utf16), element) }
            else { try setProperty(id, Units("length".utf16), .number(Double(n) + 1)) }
        case .beginClass(let code, let derived, let privateNames):
            let heritage = try popValue()
            try beginClass(code, derived: derived, heritage: heritage, privateNames: privateNames)
        case .classElement(let member, let isStatic, let isPrivate):
            let key = try popValue()
            guard case .value(.object(let id)) = frame.stack.last, let cls = heap[id].classDefinition else { throw InterpreterFault.invalidProgram }
            try addMember(member, to: cls, constructor: id, key: key, isStatic: isStatic, isPrivate: isPrivate)
        case .finishClass(let name):
            guard case .value(.object(let id)) = frame.stack.last, let cls = heap[id].classDefinition else { throw InterpreterFault.invalidProgram }
            if !name.isEmpty { scopes[cls.environment].values[name] = .object(id) }
            defer { cls.pendingComputedName = nil }
            try initializeElements(cls.statics, on: .object(id))
            if let name = cls.pendingComputedName { heap[id].hidden("name",.string(name)) }
        case .object: push(allocate(HeapObject(prototype: prototypes["Object"])))
        case .defineProperty(let form, let method):
            let v = try popValue(), key = try propertyKey(popValue())
            guard case .value(.object(let id)) = frame.stack.last else { throw InterpreterFault.invalidProgram }
            if method, let fn = objectID(v) {
                let prefix = form == .getter ? "get " : form == .setter ? "set " : ""
                heap[fn].hidden("name", .string(Units(prefix.utf16) + key.functionName))
                heap[fn].homeObject = id
            }
            switch form {
            case .data: heap.update(id) { $0.set(key, v) }
            case .getter, .setter:
                var pair = heap[id].accessors[key] ?? Accessor()
                if form == .getter { pair.getter = v } else { pair.setter = v }
                heap[id].set(key, .undefined)
                heap[id].accessors[key] = pair
            case .prototype:
                if case .object(let p) = v { heap[id].prototype = p }
                else if v.same(.null) { heap[id].prototype = nil }
            }
        default: throw InterpreterFault.invalidProgram
        }
    }

    private func stepControl(_ opInstruction: Instruction) throws {
        switch opInstruction {
        case .branch(let dest, let scopesToLeave, let depth):
            var env = frame.environment
            for _ in 0..<scopesToLeave {
                guard let parent = scopes[env].parent else { throw InterpreterFault.invalidProgram }
                env = parent
            }
            try resume(.jump(dest, environment: env, handlers: depth, value: frame.completion))
        case .optionalBase(let target):
            let operand = try pop()
            let base: Value
            if case .callee(let v, let receiver, _) = operand {
                base = v
                frame.stack.append(.callee(v, receiver, directEval: false))
            } else {
                base = try read(operand)
                push(base)
            }
            if base.same(.null) || base.same(.undefined) { _ = try pop(); push(.undefined); frame.pc = target }
        case .shortCircuit(let op, let target), .logicalAssignment(let op, let target):
            let lhs = try popValue()
            let skip = op == "??" ? !lhs.same(.null) && !lhs.same(.undefined) : lhs.booleanValue(in:self) == (op == "||")
            if skip {
                if case .logicalAssignment = opInstruction { _ = try pop() }
                push(lhs)
                frame.pc = target
            }
        case .enterBlock(let kinds, let functions):
            frame.environment = scope(frame.environment, kinds)
            for fn in functions { try store(.name(fn.name, frame.environment), function(fn), initialize: true) }
        case .simpleCatch(let name): scopes[frame.environment].catchName = name
        case .annexCopy(let name):
            if frame.annexCopies.contains(frame.pc - 1), let v = scopes[frame.environment].values[name] {
                let vars = frame.variableEnvironment
                if vars == rootScope { try setProperty(global, name, v) }
                else {
                    // Only eval-created variable bindings can be deleted between
                    // declaration instantiation and entry into the function's block.
                    if scopes[vars].kinds[name] == nil {
                        scopes[vars].kinds[name] = .variable
                        scopes[vars].deletable.insert(name)
                    }
                    scopes[vars].values[name] = v
                }
            }
        case .enterWith:
            let obj = try requireObject(popValue())
            frame.environment = scope(frame.environment)
            scopes[frame.environment].hasWith = true
            scopes[frame.environment].withBase = obj
        case .enter(let kinds): frame.environment = scope(frame.environment, kinds)
        case .nextIteration:
            frame.environment = scopes.allocate(scopes[frame.environment])
        case .leave:
            guard let p = scopes[frame.environment].parent else { throw InterpreterFault.invalidProgram }
            frame.environment = p
        case .saveIterationResource(let dest):
            guard !frame.stack.isEmpty else { throw InterpreterFault.invalidProgram }
            frame.handlers.append(Handler(action:.cleanup(dest),environment:frame.environment,height:frame.stack.count-1))
        case .addResource(let asynchronous):
            let value = try popValue()
            guard !frame.handlers.isEmpty, case .cleanup = frame.handlers.last?.action else { throw InterpreterFault.invalidProgram }
            if let item = try disposalEntry(for:value, async:asynchronous) {
                let index = frame.handlers.count - 1
                let resources = frame.handlers[index].resources ?? DisposalResources()
                resources.entries.append(item)
                frame.handlers[index].resources = resources
            }
            push(value)
        case .disposeResources(let resumeAt):
            guard let handler = frame.handlers.last, case .resume(let completion) = handler.action else { throw InterpreterFault.invalidProgram }
            let earlier: Value? = if case .thrown(let value) = completion { value } else { nil }
            if let resources = handler.resources, let pending = try disposeBindings(resources, earlier:earlier) { push(pending) }
            else { frame.pc = resumeAt }
        case .saveHandler(let dest):
            frame.handlers.append(Handler(action: .capture(dest), environment: frame.environment, height: frame.stack.count))
        case .saveFinally(let dest):
            frame.handlers.append(Handler(action: .cleanup(dest), environment: frame.environment, height: frame.stack.count))
        case .runFinally:
            guard let h = frame.handlers.popLast(), case .cleanup(let dest) = h.action else { throw InterpreterFault.invalidProgram }
            if let dest { enterFinalizer(h, at: dest, pending: .normal(frame.completion, next: frame.pc)) }
        case .resumeFinally:
            guard let h = frame.handlers.popLast(), case .resume(let pending) = h.action else { throw InterpreterFault.invalidProgram }
            try resume(pending)
        case .removeHandler:
            guard frame.handlers.popLast() != nil else { throw InterpreterFault.invalidProgram }
        case .freshIteration:
            let old = scopes[frame.environment]
            guard let parent = old.parent else { throw InterpreterFault.invalidProgram }
            frame.environment = scope(parent, old.kinds)
        case .closeIteration:
            guard case .iterator(let it) = try pop(), let h = frame.handlers.popLast(),
                  case .closeIterator = h.action else { throw InterpreterFault.invalidProgram }
            try close(it)
        case .iterate(let keys):
            let input = try popValue()
            let it: Iteration
            if !keys, case .object(let id) = input, let ordinary = ordinaryArrayIterator(id) {
                it = ordinary
            } else { it = try iteration(input,keys:keys) }
            it.sourceExpression = frame.program.sourceAt[frame.pc-1]
            frame.handlers.append(Handler(action: .closeIterator(it), environment: frame.environment, height: frame.stack.count))
            frame.stack.append(.iterator(it))
        case .iterateAsync:
            frame.stack.append(.iterator(try asyncIteration(popValue())))
        case .asyncNext:
            guard case .iterator(let it) = frame.stack.last, case .protocolIterator(let obj, let next) = it.source else { throw InterpreterFault.invalidProgram }
            it.done = true
            push(try invokeCallback(next, receiver: obj, arguments: []))
        case .asyncStep(let end):
            let result = try popValue()
            guard case .iterator(let it) = frame.stack.last else { throw InterpreterFault.invalidProgram }
            guard objectID(result) != nil else { throw Problem.js("TypeError") }
            if try property(result, Units("done".utf16)).booleanValue(in:self) { frame.pc = end }
            else {
                let v = try property(result, Units("value".utf16))
                it.done = false
                push(v)
            }
        case .asyncClose(let skip):
            guard case .iterator(let it) = frame.stack.last, case .protocolIterator(let obj, _) = it.source else { throw InterpreterFault.invalidProgram }
            if it.done { frame.pc = skip; break }
            it.done = true
            let method = try property(obj, Units("return".utf16))
            if method.same(.null) || method.same(.undefined) { frame.pc = skip }
            else { push(try invokeCallback(method, receiver: obj, arguments: [])) }
        case .requireIteratorObject:
            guard try objectID(popValue()) != nil else { throw Problem.js("TypeError") }
        case .closeError:
            let value = try popValue()
            if case .resume(.thrown) = frame.handlers.last?.action { break }
            throw GuestThrow(value: value)
        case .advanceIterator(let end):
            guard case .iterator(let it) = try pop() else { throw InterpreterFault.invalidProgram }
            let v = try next(it)
            frame.stack.append(.iterator(it))
            if let v { push(v) } else { frame.pc = end }
        default: throw InterpreterFault.invalidProgram
        }
    }

    private func stepPattern(_ opInstruction: Instruction) throws {
        switch opInstruction {
        case .parameter(let i, let rest):
            let args = frame.parameterArguments
            if rest { push(makeArray(Array(args.dropFirst(i)))) }
            else { push(i < args.count ? args[i] : .undefined) }
        case .skipDefault(let dest):
            let v = try popValue()
            if !v.same(.undefined) { push(v); frame.pc = dest }
        case .patternNext(let hasRef, let rest):
            let ref = hasRef ? try pop() : nil
            guard case .iterator(let it) = frame.stack.last else { throw InterpreterFault.invalidProgram }
            if let ref { frame.stack.append(ref) }
            if rest {
                var values: [Value] = []
                while let value = try next(it) {
                    guard values.count < 100_000 else { throw Problem.limit("destructuring length") }
                    values.append(value)
                }
                push(makeArray(values))
            } else { push(try next(it) ?? .undefined) }
        case .patternObject(let firstKey):
            let base = try popValue()
            guard !base.same(.null), !base.same(.undefined) else {
                let property = firstKey.map { Units(" property '".utf16) + $0 + Units("' from".utf16) } ?? []
                throw GuestThrow(value:newError("TypeError", message:Units("Cannot destructure".utf16) + property + Units(" null or undefined value".utf16)))
            }
            frame.stack.append(.objectPattern(ObjectPatternSource(base)))
        case .patternKey:
            let key = try propertyKey(popValue())
            guard case .objectPattern(let base) = frame.stack.last else { throw InterpreterFault.invalidProgram }
            base.excluded.insert(key)
            push(key.value)
        case .patternProperty(let hasRef, let rest, let privateKey):
            let ref = hasRef ? try pop() : nil
            let key = rest || privateKey != nil ? nil : try propertyKey(popValue())
            guard case .objectPattern(let base) = frame.stack.last else { throw InterpreterFault.invalidProgram }
            if let ref { frame.stack.append(ref) }
            if let privateKey {
                push(objectID(base.value).flatMap { heap[$0].builtinPrivateFields?[privateKey] } ?? .undefined)
                return
            }
            if let key { push(try property(base.value, key)) }
            else { push(try restObject(base.value, excluding: base.excluded)) }
        default: throw InterpreterFault.invalidProgram
        }
    }

    private func stepOperator(_ opInstruction: Instruction) throws {
        switch opInstruction {
        case .update(let delta, let prefix):
            let ref = try readWriteReference(pop())
            let previous = try primitive(read(ref))
            let old: Value, value: Value
            if case .bigint(let n) = previous {
                old = previous
                value = try .bigint(n.adding(delta < 0 ? BigInteger.one.negated : .one))
            } else {
                let n = try previous.numeric()
                old = .number(n)
                value = .number(n + Double(delta))
            }
            try store(ref, value)
            push(prefix ? value : old)
        case .unary(let op):
            let operand = try pop()
            if op == "delete" {
                switch operand {
                case .superMember: throw GuestThrow(value:newError("ReferenceError",message:Units("Cannot delete a super property".utf16)))
                case .name(let name, let environment, _):
                    if frame.strict { throw Problem.js("SyntaxError") }
                    let key = Units(name.utf16)
                    if let id = environment, id != rootScope || (scopes[rootScope].kinds[key] != nil && scopes[rootScope].kinds[key] != .variable) {
                        let ok = scopes[id].deletable.remove(key) != nil
                        if ok { scopes[id].kinds[key] = nil; scopes[id].values[key] = nil }
                        push(.bool(ok))
                    } else {
                        let ok = !heap[global].permanent.contains(key)
                        if ok { heap[global].remove(key); scopes[rootScope].kinds[key] = nil }
                        push(.bool(ok))
                    }
                case .objectBinding(let base, let name): push(try reflect("Reflect.deleteProperty", [base, .string(Units(name.utf16))]))
                case .property(let base, let key, _):
                    let obj = try requireObject(base)
                    let ok = try reflect("Reflect.deleteProperty", [obj, key])
                    if !ok.booleanValue(in:self) && frame.strict { throw typeError("Unable to delete property.") }
                    push(ok)
                default: push(.bool(true))
                }
                break
            }
            let arg = try read(operand, allowMissing: op == "typeof")
            switch op {
            case "toString": push(try .string(textValue(arg)))
            case "!": push(.bool(!arg.booleanValue(in:self)))
            case "+": push(try .number(numberValue(arg)))
            case "-":
                let numeric = try primitive(arg)
                if case .bigint(let n) = numeric { push(.bigint(n.negated)) } else { push(try .number(-numeric.numeric())) }
            case "~":
                let numeric = try primitive(arg)
                if case .bigint(let n) = numeric { push(try .bigint(n.negated.adding(BigInteger.one.negated))) }
                else { push(try .number(Double(~Int32(bitPattern: uint32(numeric.numeric()))))) }
            case "void": push(.undefined)
            case "typeof": push(typeOf(arg))
            default: throw InterpreterFault.invalidProgram
            }
        case .binary(let op):
            let rhs = try popValue(), lhs = try popValue()
            if op == "instanceof" {
                push(try .bool(instanceOf(lhs, rhs)))
            } else if op == "in" {
                guard objectID(rhs) != nil else {
                    let pc = frame.pc - 1
                    if let expression = frame.program.sourceAt[pc] {
                        let start = frame.program.offsets[pc]
                        if expression.indices.contains(start) {
                            let operand = String(decoding: expression[start...], as: UTF16.self)
                            let snippet = String(decoding: expression, as: UTF16.self)
                            throw typeError(operand + " is not an Object. (evaluating '" + snippet + "')")
                        }
                    }
                    throw Problem.js("TypeError")
                }
                push(try .bool(hasProperty(rhs, propertyKey(lhs))))
            } else { push(try applyBinary(op, lhs, rhs)) }
        default: throw InterpreterFault.invalidProgram
        }
    }


    private func fillLoop(_ loop: ArrayFillLoop) -> Bool {
        guard !scopes[frame.environment].hasWith else { return false }
        func local(_ name: String) -> ScopeHandle? {
            guard let id = owner(name), id != rootScope, scopes[id].imports[Units(name.utf16)] == nil else { return nil }
            return id
        }
        func integer(_ value: Value?) -> Int? {
            guard case .number(let n) = value, abs(n) <= 4_294_967_295, let i = Int(exactly:n),
                  n != 0 || n.sign == .plus else { return nil }
            return i
        }
        func bound(_ operand: ArrayFillLoop.Operand) -> Int? {
            switch operand {
            case .number(let n): return integer(.number(n))
            case .local(let s):
                guard s != loop.index, s != loop.counter, let id = local(s) else { return nil }
                return integer(scopes[id].values[s])
            }
        }
        guard let valueScope = local(loop.counter), let indexScope = local(loop.index),
              [.mutable,.variable].contains(scopes[valueScope].kinds[loop.counter]), [.mutable,.variable].contains(scopes[indexScope].kinds[loop.index]),
              let value = integer(scopes[valueScope].values[loop.counter]), let index = integer(scopes[indexScope].values[loop.index]),
              let limit = bound(loop.upper), let targetScope = local(loop.array), case .object(let id) = scopes[targetScope].values[loop.array],
              let length = heap[id].arrayLength, Int(length) == index, heap[id].extensible,
              !heap[id].readOnly.contains(Units("length".utf16)) else { return false }
        if loop.callsPush {
            // Only skip repeated lookups when the ordinary array inherits this
            // realm's original method directly. An accessor may run guest code.
            let key = Units("push".utf16)
            guard let proto = prototypes["Array"], heap[id].prototype == proto,
                  heap[id].proxy == nil, heap[id].accessors[key] == nil, heap[id].values[key] == nil,
                  heap[proto].accessors[key] == nil, heap[proto].values[key]?.same(builtin("Array.prototype.push")) == true
            else { return false }
        }
        var count = min(limit - value + (loop.inclusive ? 1 : 0), 65_536, Int(UInt32.max) - index, instructionBudget - steps)
        if let check = loop.boundary {
            guard let stop = bound(check.limit) else { return false }
            let first = check.counter == loop.index && loop.separateIndex ? index + 1 : value
            count = min(count, stop - first + (check.inclusive ? 1 : 0))
        }
        guard count >= 2 else { return false }
        guard hasOrdinaryIndexedPrototypes(id) else { return false }
        // All stores append new ordinary properties. No inherited setter or
        // guest conversion can run between the first store and the last.
        guard heap[id].values.appendCounterValues(start:value,count:count,at:length) else { return false }
        heap[id].arrayLength = UInt32(index + count)
        heap[id].set(Units("length".utf16), .number(Double(index+count)))
        let old = frame.environment
        if loop.separateIndex { scopes[indexScope].values[loop.index] = .number(Double(index+1)) }
        if loop.freshBindings {
            frame.environment = scopes.allocate(scopes[old])
        }
        if loop.separateIndex {
            scopes[indexScope == old ? frame.environment : indexScope].values[loop.index] = .number(Double(index+count))
        }
        scopes[valueScope == old ? frame.environment : valueScope].values[loop.counter] = .number(Double(value+count))
        frame.completion = loop.boundary == nil ? .number(Double(loop.callsPush ? index+count : value+count-1)) : .undefined
        steps += count
        return true
    }

    func collectObjects(betweenJobs watermark: CallbackWatermark? = nil) {
        guard reentries == callbackBarriers.count,
              reentries == suspendedCallStacks.count + suspendedModuleCallers.count,
              joining.isEmpty, proxyDepth == 0, callRedirectDepth == 0 else { return }
        // A long promise job may enter guest code many times before returning
        // to the queue. Protect the job's native captures at guest safepoints.
        var watermark = watermark
        if watermark == nil, let job = collectingPromiseJob, reentries > job.depth {
            watermark = job.watermark
        }
        if watermark == nil {
            guard jobDrainDepth == 0, jobs.isEmpty else { return }
        } else if jobDrainDepth != 1 { return }
        heap.collectionRequested = false
        collectionBarrierDepth = nil
        heap.nextCollection = heap.count + max(32_768, heap.liveCount / 2)
        let retainedSymbols = callbackBarriers.reduce(watermark?.symbols ?? 0) { max($0, $1.watermark.symbols) }
        let trace = HeapTrace(retainedSymbolsThrough:retainedSymbols)
        if watermark != nil {
            for case let job? in jobs.dropFirst(jobCursor) {
                guard let roots = job.roots else { return }
                roots(trace)
            }
        }
        func visitScope(_ record: Scope) {
            trace.scope(record.parent); trace.value(record.withBase); trace.value(record.argumentsBeforeDestructuring)
            record.values.visitValues(trace.value); record.imports.values.forEach(trace.moduleBinding)
        }
        // Native callers can hold pre-entry values in Swift locals until a callback
        // or microtask checkpoint returns, including across nested module evaluation.
        let retained = callbackBarriers.reduce(watermark?.objects ?? 0) { max($0, $1.watermark.objects) }
        if retained > 0 {
            heap.visitAllocated(before:retained) { trace.object($0) }
        }
        let retainedScopes = callbackBarriers.reduce(watermark?.scopes ?? 0) { max($0, $1.watermark.scopes) }
        if retainedScopes > 0 { scopes.visitRecords(before:retainedScopes,visitScope) }
        for barrier in callbackBarriers { barrier.roots.forEach(trace.value) }
        for (parents, saved) in suspendedCallStacks {
            parents.forEach(trace.frame); trace.frame(saved)
        }
        for (parents, saved) in suspendedModuleCallers {
            parents.forEach(trace.frame); trace.frame(saved)
        }
        trace.value(activeNative)
        trace.realm(activeRealm)
        let realmForScope = Dictionary(uniqueKeysWithValues:realmRecords.records.values.map { ($0.scope,$0.id) })
        for realm in realmRecords.records.values where !realm.collectibleShellGlobal { trace.realm(realm.id) }
        func visitRealm(_ realm: RealmRecord) {
            realm.moduleParseFailures.values.forEach(trace.value)
            trace.scope(realm.scope); trace.object(realm.global)
            trace.value(realm.rejectionCallback)
            trace.object(realm.wasmJSTag)
            if let fallback = realm.intlFallback { trace.symbol(fallback) }
            realm.intrinsics.values.forEach(trace.object); realm.prototypes.values.forEach(trace.object)
            for members in realm.members.values { members.values.forEach(trace.value) }
            for (_,v) in realm.templates.values { trace.value(v) }
            for m in realm.modules.values {
                trace.scope(m.scope); trace.value(m.namespace); trace.value(m.deferredNamespace); trace.value(m.meta); trace.value(m.failure); trace.value(m.linkFailure); trace.value(m.evaluationFailure); trace.object(m.evaluation)
            }
        }
        #if os(macOS)
        browser?.traceRoots(trace)
        #endif
        pendingBrowserImports.forEach { trace.object($0) }
        for exception in browserModuleExceptions.values { trace.value(exception.value) }
        for module in preparedBrowserModules.values { trace.value(module.json) }
        trace.value(lastException)
        pendingRejections.forEach(trace.object)
        keptObjects.forEach(trace.object); keptSymbols.forEach(trace.symbol); cleanupTasks.forEach(trace.object)
        callers.forEach(trace.frame); trace.frame(frame)
        for timer in shellTimers { trace.value(timer.callback) }
        for w in sharedWaiters { trace.object(w.promise) }
        for w in atomicWaiters { trace.object(w.buffer); trace.object(w.promise) }
        for (p,v) in atomicTasks { trace.object(p); trace.value(v) }
        for (id,g) in asyncGenerators where g.head < g.queue.count { trace.object(id) }
        while !trace.realms.isEmpty || !trace.objects.isEmpty || !trace.environments.isEmpty || trace.propagateWeakValues() {
            while let id = trace.realms.popLast() { visitRealm(realmRecords[id]) }
            while let env = trace.environments.popLast() {
                trace.realm(realmForScope[env])
                visitScope(scopes[env])
            }
            while let id = trace.objects.popLast() {
                guard heap.read(id, { trace.visit($0,id:id) }) else { return }
                if case .suspended(let saved,_) = generators[id] { trace.frame(saved) }
                if let gen = asyncGenerators[id] {
                    if case .suspended(let saved,_) = gen.state { trace.frame(saved) }
                    for request in gen.queue.dropFirst(gen.head) { trace.value(request.argument); trace.object(request.promise) }
                }
            }
        }
        trace.removeDeadKeys()
        for (id,target) in trace.weakRefs where !trace.live(target) { heap[id].weakTarget = .undefined }
        for (id,registry) in trace.registries where registry.clearDeadTargets(trace.live) && !registry.cleanupScheduled {
            registry.cleanupScheduled = true
            cleanupTasks.append(id)
        }
        generators = generators.filter { trace.marked.contains($0.key) }
        asyncGenerators = asyncGenerators.filter { trace.marked.contains($0.key) }
        #if os(macOS)
        browser?.releaseUnreachableWrappers(trace.marked)
        #endif
        heap.sweep(keeping:trace.marked)
        realmRecords.sweep(trace.markedRealms)
        if !callbackBarriers.isEmpty && heap.liveCount >= 32_768 {
            collectionBarrierDepth = callbackBarriers.count
        }
        allocatedBufferBytes = trace.bufferBytes
        nextBufferCollection = allocatedBufferBytes + max(1_048_576, (32 * 1_048_576 - allocatedBufferBytes) / 4)
        scopes.collect(trim:true)
    }

    func checkJobBudget() throws {
        if let shellDeadline {
            if Self.shellClockNanoseconds >= shellDeadline { throw Problem.limit("shell watchdog") }
        } else if jobsRunThisCheckpoint >= 100_000 { throw Problem.limit("promise job budget") }
        if browserTerminationRequested?() == true { throw Problem.limit("worker terminated") }
    }

    func pollNativeTraversal() throws {
        guard steps < instructionBudget else { throw Problem.limit("instruction budget") }
        steps += 1
        if browserTerminationRequested?() == true { throw Problem.limit("worker terminated") }
        if let shellDeadline, Self.shellClockNanoseconds >= shellDeadline { throw Problem.limit("shell watchdog") }
    }

    private var instructionBudget = 2_000_000
    private var nextPoll = 8192
    private var steps = 0 { didSet { if steps < oldValue { nextPoll = 8192 } } }
    private var reentries = 0
    private var callbackBarriers: [(watermark:CallbackWatermark,roots:[Value])] = []
    // A conservative sweep is due again only after unwinding a callback.
    // While a proxy trap holds native roots the collector cannot run. Keep
    // requests pending until the first eligible dispatch after it returns.
    private var collectionDueAtDispatch: Bool {
        proxyDepth == 0 && (heap.collectionRequested ||
            (collectionBarrierDepth.map { callbackBarriers.count < $0 } ?? false))
    }
    private var collectionBarrierDepth: Int?
    private var collectingPromiseJob: (watermark: CallbackWatermark, depth: Int)?

    func runPromiseJob(_ job: QueuedPromiseJob) throws {
        let previous = collectingPromiseJob
        collectingPromiseJob = (callbackWatermark, reentries)
        defer { collectingPromiseJob = previous }
        try job.run(self)
    }

    private func installRegisterState(_ first: RegisterFunction.Suspension) {
        var state = first
        while true {
            let child = state.child
            state.child = nil
            let environment = frame.environment
            state.install(in:environment,scope:&scopes[environment],stack:&frame.stack,enteringChild:child != nil)
            if let iterator = state.iterator {
                frame.handlers.append(Handler(action:.closeIterator(iterator),environment:environment,height:0))
                frame.registerCaller = nil
                frame.registerResumePC = -1
                frame.pendingRegisterCall = false
            } else {
                frame.pendingRegisterCall = state.canPassCall && child == nil
                frame.registerCaller = state.resumePC >= 0 ? state : nil
                frame.registerResumePC = state.resumePC
            }
            frame.pc = state.pc
            frame.completion = state.completion
            guard let child else { return }

            // Children here are warmed, synchronous and have simple
            // parameters. No call, allocation of a guest object or poll can
            // intervene between their guards and this transfer. The caller's
            // original call PC remains available to exception handling.
            let fn = child.closure
            guard let call = state.pendingArguments(), case .object(let id) = call.target,
                  let layout = fn.function.body.activation else { preconditionFailure("Invalid register child") }
            let replaced = frame.program.tailCalls.contains(state.pc) && frame.handlers.isEmpty
            let consumed = fn.function.generator ? 2 : 1
            frame.pc += consumed
            steps += consumed + child.cost
            let env = scopes.allocate(layout.scope(parent:fn.environment,hasWith:scopes[fn.environment].hasWith,
                                                   arguments:call.arguments))
            var receiver = fn.function.arrow ? fn.lexicalThis.receiver ?? .undefined : call.receiver
            if !fn.function.arrow, !fn.function.body.strict, receiver.same(.undefined) || receiver.same(.null) {
                receiver = .object(global)
            }
            var next = Frame(realm:activeRealm,executable:fn.function.executable,environment:env,
                             receiver:receiver,variableEnvironment:env)
            swap(&frame,&next)
            if !replaced { callers.append(consume next) }
            frame.calleeID = id
            frame.parameterArguments = call.arguments
            frame.binding = fn.function.arrow ? fn.lexicalThis : CallBinding(receiver,function:id,home:heap[id].homeObject)
            state = child.state
        }
    }

    private func resumeRegisterExecution() -> Bool {
        let caller = frame.registerCaller
        frame.registerCaller = nil
        frame.registerResumePC = -1
        var installed = false
        defer {
            if !installed { caller?.restorePrefix(in:frame.environment,stack:&frame.stack) }
        }
        let budget = min(4096,min(nextPoll,instructionBudget)-steps-1)
        // Generator loops exit before yield, return and fallthrough. The VM
        // retains ownership of suspension and iterator result construction.
        guard !callers.isEmpty, frame.constructed == nil, frame.asyncPromise == nil,
              budget > 0, !collectionDueAtDispatch,
              scopes.count < 249_998, heap.liveCount < heap.maximumLiveObjects,
              frame.environment == frame.variableEnvironment, frame.handlers.isEmpty,
              let id = frame.calleeID, let fn = heap.read(id, { $0.closure }),
              let program = caller?.program ?? (frame.generatorID == nil ? fn.function.preparation.registerFunction
                                                     : fn.function.preparation.generatorLoop) else { return false }
        let input = RegisterFunction.Input(environment:frame.environment,pc:frame.pc,locals:scopes[frame.environment].values,
                                           caller:caller,stack:frame.stack,completion:frame.completion)
        let receiver = fn.function.arrow ? fn.lexicalThis.receiver : frame.receiver
        switch program.run(in:self,closure:fn,receiver:receiver,arguments:frame.parameterArguments,budget:budget,input:input) {
        case .resume(let state,let cost):
            steps += cost
            installRegisterState(state)
        case .returned(let result,let cost):
            steps += cost
            frame = callers.removeLast()
            deliverReturn(result)
        case .untouched: return false
        }
        installed = true
        return true
    }

    private func execute() throws {
        let savedRealm = activeRealm
        defer { activeRealm = savedRealm }
        func implicitError(_ name: String, _ detail: String?) throws {
            let owner = activeRealm
            let error = newError(name,detail:detail)
            if try !handle(error) {
                if owner != savedRealm { throw GuestThrow(value:error) }
                throw Problem.js(name,detail)
            }
        }
        while true {
            activeRealm = frame.realm
            if frame.callbackPostlude != 0 { try resumeVisitor(); continue }
            if frame.pc == frame.registerResumePC, resumeRegisterExecution() { continue }
            if frame.pc == frame.program.code.count {
                if callers.isEmpty { return }
                do { try finish(.undefined) }
                catch let thrown as GuestThrow { if try !handle(thrown.value) { throw thrown } }
                catch Problem.js(let name, let detail) { try implicitError(name,detail) }
                continue
            }
            steps += 1
            if steps >= nextPoll {
                nextPoll = steps + 8192
                if browserTerminationRequested?() == true { throw Problem.limit("worker terminated") }
                if let shellDeadline, Self.shellClockNanoseconds >= shellDeadline { throw Problem.limit("shell watchdog") }
                if heap.count >= heap.nextCollection || heap.packedCollectionDue || heap.timedCollectionDue() { collectObjects() }
            }
            // A native loop may enter another guest callback before the outer
            // VM executes a single instruction. Only repeat its conservative
            // sweep once a safepoint actually has fewer active barriers.
            if collectionDueAtDispatch {
                collectObjects()
            }
            guard steps <= instructionBudget else { throw Problem.limit("instruction budget") }
            guard scopes.count <= 250_000 else { throw Problem.limit("scope limit") }
            if heap.liveCount > heap.maximumLiveObjects {
                collectObjects()
                guard heap.liveCount <= heap.maximumLiveObjects else { throw Problem.limit("object limit") }
            }
            let op = frame.program.code[frame.pc]
            frame.pc += 1
            do { try step(op) }
            catch let thrown as GuestThrow {
                if try !handle(thrown.value) { throw thrown }
            } catch Problem.js(let name, let detail) {
                try implicitError(name,detail)
            }
        }
    }

    // Intrinsic operations (e.g. getters and Array.map) may re-enter guest code.
    // Save the outer frames so abrupt completion returns to the invoking instruction.
    var callbackWatermark: CallbackWatermark {
        CallbackWatermark(objects:heap.count,symbols:nextSymbolID,scopes:scopes.nextAllocation)
    }

    func withCallbackFrame<T>(hostRoots: [Value]? = nil, watermark: CallbackWatermark? = nil, _ body: () throws -> T) throws -> T {
        guard reentries < callbackNestingLimit else { throw stackOverflow() }
        if let watermark, let hostRoots {
            callbackBarriers.append((watermark,hostRoots))
        } else if let hostRoots, reentries == 0 {
            callbackBarriers.append((CallbackWatermark(objects:0,symbols:0,scopes:0),hostRoots))
        } else { callbackBarriers.append((callbackWatermark,[])) }
        defer { callbackBarriers.removeLast() }
        reentries += 1
        let outer = frame, saved = callers
        suspendedCallStacks.append((saved, outer))
        defer { suspendedCallStacks.removeLast(); frame = outer; callers = saved; reentries -= 1 }
        frame = Frame(realm:activeRealm, executable:nativeProgram, environment: rootScope, receiver: .undefined)
        let nativeCaller = activeNative
        frame.nativeCaller = nativeCaller
        activeNative = nil
        defer { activeNative = nativeCaller }
        callers = []
        return try body()
    }

    func invokeCallback(_ callee: Value, receiver: Value, arguments: [Value], newTarget: Value? = nil, hostTask: Bool = false,
                        watermark: CallbackWatermark? = nil, holding: Value = .undefined) throws -> Value {
        let roots = hostTask || watermark != nil ? [callee,receiver,newTarget ?? .undefined,holding] + arguments : nil
        return try withCallbackFrame(hostRoots:roots,watermark:watermark) {
            try invoke(callee, receiver: receiver, arguments: arguments, construct: newTarget != nil, newTarget: newTarget)
            try execute()
            return try popValue()
        }
    }

    package func isShellWatchdog(_ error: any Error) -> Bool {
        if case Problem.limit("shell watchdog") = error { return true }
        return false
    }

    package func shellTaskException(_ error: any Error) throws -> String? {
        let value: Value
        switch error {
        case let thrown as GuestThrow: value = thrown.value
        case Problem.js(let name, let detail): value = newError(name,detail:detail)
        default: return nil
        }
        lastException = value
        let description = try textValue(value)
        var output = String(decoding:description, as:UTF16.self)
        if let id = objectID(value), case .string(let stack) = heap[id].values[Units("stack".utf16)], !stack.isEmpty {
            output += "\n" + String(decoding:stack, as:UTF16.self)
        }
        return output
    }

    // Nested importScripts evaluations publish their thrown value in this realm.
    // Limit its lifetime to the native operation that requested the import.
    func invokeImportedScripts(_ invoke: () -> String) throws -> String {
        lastException = nil
        defer { lastException = nil }
        let result = invoke()
        guard result == "throw-imported-script" else { return result }
        guard let lastException else { throw Problem.js("Error") }
        throw GuestThrow(value: lastException)
    }

    package func dumpLastShellException(_ output: (String) -> Void) {
        guard let error = lastException else { return }
        func string(_ value: Value) throws -> String {
            String(decoding:try textValue(value),as:UTF16.self)
        }
        do {
            output("Exception: " + (try string(error)))
            let name = try property(error,Units("name".utf16))
            let url = try property(error,Units("sourceURL".utf16))
            let line = try property(error,Units("line".utf16))
            let stack = try property(error,Units("stack".utf16))
            if try string(name) == "SyntaxError", (!url.same(.undefined) && !url.same(.null)) || (!line.same(.undefined) && !line.same(.null)) {
                output("at " + (try string(url)) + ":" + (try string(line)))
            }
            if !stack.same(.undefined) && !stack.same(.null) {
                let text = try string(stack)
                if !text.isEmpty { output(text) }
            }
        } catch {
            // JSC stops displaying an uncaught exception if inspecting it throws.
            return
        }
    }

    public var lastExceptionMessage: String? {
        guard let thrown = lastException else { return nil }
        let raw: Units
        if let id = objectID(thrown), case .string(let message) = heap[id].values[Units("message".utf16)] {
            raw = message
        } else if case .string(let message) = thrown { raw = message }
        else { return nil }
        return String(decoding:raw.prefix(4096),as:UTF16.self)
    }

    public func lastExceptionIsInstance(of name: String) throws -> Bool {
        guard let value = lastException else { return false }
        let constructor = try property(.object(global), Units(name.utf16))
        return try isCallable(constructor) && ordinaryInstanceOf(value, constructor)
    }

    // Return false when the shell should collect another line of the same script.
    package func runInteractiveScript(_ source: String, origin: String, allowContinuation: Bool, atEOF: Bool = false,
                                      output: @escaping (String) -> Void) throws -> Bool {
        let previous = allowInteractiveLexicalRedeclaration
        allowInteractiveLexicalRedeclaration = true
        defer { allowInteractiveLexicalRedeclaration = previous }

        var needsMoreInput = false
        let result = try runScriptWithCompletion(source, origin: origin, sourceName: "", onSyntaxDiagnostic: { recovery, message, line in
            if allowContinuation && recovery == .recoverable {
                needsMoreInput = true
            } else if atEOF {
                output("Exception: SyntaxError: \(message)")
            } else {
                output("\(message):\(line)")
            }
        }) { value in
            output(interactiveText(value, pretty: true))
        }
        if needsMoreInput { return false }
        switch result.kind {
        case "syntax": return true
        case "throw", "error":
            output("Exception: " + interactiveText(lastException ?? .undefined, pretty: false))
        case "unsupported", "limit":
            output("Exception: SwiftHarness: \(result.kind): \(result.detail ?? "")")
        default: break
        }
        // JSC displays the completion before running the prompt's promise jobs.
        try drainJobs()
        return true
    }

    private func interactiveText(_ value: Value, pretty: Bool) -> String {
        guard let units = try? textValue(value) else { return "" }
        let text = String(decoding: units, as: UTF16.self)
        guard pretty else { return text }
        switch value {
        case .string: return "\"" + text + "\""
        case .bigint: return text + "n"
        case .object(let id) where heap[id].arrayLength != nil: return "[" + text + "]"
        default: return text
        }
    }

    public func evaluate(_ source: String, strict: Bool = false, origin: String? = nil, module: Bool = false) throws -> ScriptResult {
        try runScript(source, strict:strict, origin:origin, module:module, captureResult:true)
    }

    package func runScript(_ source: String, strict: Bool = false, origin: String? = nil, module: Bool = false,
                           captureResult: Bool = false, sourceName: String? = nil, stringCompletion: ((String) -> Void)? = nil,
                           onClassicParseError: (() -> Void)? = nil) throws -> ScriptResult {
        try runScriptWithCompletion(source, strict: strict, origin: origin, module: module, captureResult: captureResult,
                                    sourceName: sourceName, onClassicParseError: onClassicParseError) { value in
            if let stringCompletion, case .string(let units) = value { stringCompletion(String(decoding: units, as: UTF16.self)) }
        }
    }

    func runScriptWithCompletion(_ source: String, strict: Bool = false, origin: String? = nil, module: Bool = false,
                                 captureResult: Bool = false, sourceName: String? = nil, onClassicParseError: (() -> Void)? = nil,
                                 onSyntaxDiagnostic: ((SyntaxRecovery, String, Int) -> Void)? = nil,
                                 completion: (Value) throws -> Void) throws -> ScriptResult {
        func result(_ kind: String, _ value: Value, error: String? = nil) throws -> ScriptResult {
            if captureResult { return try snapshot(kind, value, heap, errorName:error) }
            return ScriptResult(kind:kind, name:error)
        }
        lastException = nil
        if reentries == 0 && jobs.isEmpty { clearKeptObjects() }
        if shellOutput != nil {
            shellDeadline = shellFeatures.watchdogMilliseconds == 0 ? nil : Self.shellClockNanoseconds + UInt64(shellFeatures.watchdogMilliseconds) * 1_000_000
            agentHost?.beginScript(waitMilliseconds:agentWaitMilliseconds)
        }
        defer { callers.removeAll(); frame = Frame(realm:activeRealm, executable:nativeProgram, environment: rootScope, receiver: .undefined) }
        do {
            guard source.utf8.count <= scriptByteLimit else {
                return ScriptResult(kind:"limit", detail:"source exceeds " + String(scriptByteLimit / 1024) + " KiB")
            }
            if reentries == 0 { steps = 0 }
            if module {
                let id = ModuleID(url: origin ?? "swift:entry", kind: "javascript")
                let record = try loadModule(id, source: source, sourceName:moduleDisplayName != nil ? sourceName : nil)
                try linkModule(record)
                if let pending = try evaluateModule(record) {
                    if let reportModuleRejection {
                        try observe(pending) { realm, outcome in
                            if outcome.rejected {
                                let text = try? realm.textValue(outcome.value)
                                reportModuleRejection(text.map { String(decoding: $0, as: UTF16.self) } ?? "module evaluation failed")
                            }
                        }
                        return try result("return", .undefined)
                    }
                    if agentHost != nil {
                        try runShellTasks(until: { self.heap[pending].promise?.outcome != nil })
                    } else { try drainJobs() }
                    guard let outcome = heap[pending].promise?.outcome else { throw Problem.limit("unsettled top-level await") }
                    if outcome.rejected { throw GuestThrow(value: outcome.value) }
                }
                return try result("return", .undefined)
            }
            let program: Program
            var parser: Parser
            do {
                parser = try Parser(Units(source.utf16), strict:strict,origin:origin,sourceName:sourceName,nestingLimit:parserNestingLimit, hasParserStackSpace:hasParserStackSpace,explicitResources:shellFeatures.resources, deferredImports:shellFeatures.deferredImports)
            } catch Problem.js("SyntaxError", nil) {
                onClassicParseError?()
                throw Problem.js("SyntaxError")
            }
            do {
                program = try parser.parse()
            } catch Problem.js("SyntaxError", nil) {
                onClassicParseError?()
                let diagnostic = parser.syntaxDiagnostic
                if let onSyntaxDiagnostic {
                    let (recovery, _, _) = parser.inspectorSyntaxDiagnostic
                    onSyntaxDiagnostic(recovery, diagnostic.message, diagnostic.line)
                    return ScriptResult(kind:"syntax")
                }
                let error = newError("SyntaxError",message:Units(diagnostic.message.utf16))
                if let id = objectID(error) {
                    heap[id].hidden("line",.number(Double(diagnostic.line)))
                    if let file = sourceName ?? origin { heap[id].hidden("sourceURL",.string(Units(file.utf16))) }
                    heap[id].remove(Units("stack".utf16))
                }
                throw GuestThrow(value:error)
            }
            frame = Frame(realm:activeRealm, executable:ExecutableProgram(program), environment: rootScope, receiver: .object(global), variableEnvironment:rootScope)
            try instantiate(program, globalScript: true)
            if reentries == 0 { steps = 0 }
            try execute()
            let value = frame.completion
            try completion(value)
            return try result("return", value)
        } catch let thrown as GuestThrow {
            let v = thrown.value
            lastException = v
            if case .object(let id) = v, let name = heap[id].errorClass { return try result("error", v, error:name) }
            return try result("throw", v)
        } catch Problem.js(let name, let detail) { lastException = newError(name,detail:detail); return ScriptResult(kind:"error",name:name) }
        catch Problem.unsupported(let detail) { return ScriptResult(kind: "unsupported", detail: detail) }
        catch Problem.limit(let detail) { return ScriptResult(kind: "limit", detail: detail) }
    }

    func instantiateModule(_ id: ModuleID, _ program: Program) throws -> ModuleRecord {
        let env = scope(rootScope), saved = frame
        frame = Frame(realm:activeRealm, executable:ExecutableProgram(program), environment: env, receiver: .undefined, variableEnvironment: env)
        defer { frame = saved }
        try instantiate(program, globalScript: false)
        return ModuleRecord(id, program, env)
    }

    func runModuleBody(_ m: ModuleRecord) throws -> Int? {
        guard reentries < 32 else { throw Problem.limit("module execution depth") }
        let saved = frame, parents = callers
        callbackBarriers.append((callbackWatermark,[]))
        suspendedModuleCallers.append((parents, saved))
        reentries += 1
        defer {
            suspendedModuleCallers.removeLast()
            callbackBarriers.removeLast()
            frame = saved
            callers = parents
            reentries -= 1
        }
        let promise = m.program.topLevelAwait ? objectID(newPromise()) : nil
        callers = promise == nil ? [] : [Frame(realm:activeRealm, executable:nativeProgram, environment: rootScope, receiver: .undefined)]
        frame = Frame(realm:activeRealm, executable:ExecutableProgram(m.program), environment: m.scope, receiver: .undefined, variableEnvironment: m.scope, asyncPromise: promise)
        try execute()
        return promise
    }

    var joining: [Int] = []
}

public func evaluate(_ source: String) throws -> ScriptResult { try JavaScriptRealm().evaluate(source) }

extension JavaScriptRealm {
    func isConstructor(_ value: Value) -> Bool {
        var target = value
        while case .object(let id) = target, let bound = heap[id].bound { target = bound.target }
        switch target {
        case .constructor(let name,_):
            if name == "DollarVM.SimpleObject" { return true }
            return wasmConstructors.contains(name) || name == "ShadowRealm" || name == "SuppressedError" || name == "DisposableStack" || name == "AsyncDisposableStack" || temporalConstructors.contains(name) || IntlKind(rawValue: name) != nil || name == "Intl.Locale" || name == "Proxy" || name == "Iterator" || name == "WeakRef" || name == "FinalizationRegistry" || name == "Date" || CollectionKind(rawValue: name) != nil || binaryConstructors.contains(name) || name == "RegExp" || ["Object", "Function", "Promise", "GeneratorFunction", "AsyncFunction", "AsyncGeneratorFunction", "Array", "Number", "String", "Boolean", "BigInt", "Symbol"].contains(name) || errorClasses.contains(name)
        case .object(let id): return heap[id].proxy?.constructible ?? (heap[id].closure?.function.constructible == true || heap[id].shellHiddenValue != nil)
        default: return false
        }
    }

    private func privateName(_ spelling: Units) throws -> PrivateName {
        var env: ScopeHandle? = frame.environment
        while let id = env {
            if scopes[id].privateNames[spelling] != nil { return PrivateName(environment: id, spelling: spelling) }
            env = scopes[id].parent
        }
        throw Problem.js("SyntaxError")
    }

    private func beginClass(_ code: FunctionCode, derived: Bool, heritage: Value, privateNames: [Units:PrivateKind]) throws {
        var constructorParent = prototypes["Function"]
        var parent = prototypes["Object"]
        if derived {
            if heritage.same(.null) { parent = nil }
            else {
                guard isConstructor(heritage) else { throw typeError("The superclass is not a constructor.") }
                let p = try property(heritage, Units("prototype".utf16))
                parent = objectID(p)
                guard parent != nil || p.same(.null) else { throw typeError("The value of the superclass's prototype property is not an object or null.") }
                constructorParent = objectID(heritage)
            }
        }
        let cls = function(code)
        guard let id = objectID(cls), let proto = heap[id].values["prototype"].flatMap(objectID) else { throw InterpreterFault.invalidProgram }
        scopes[frame.environment].privateNames = privateNames
        heap[id].prototype = constructorParent
        heap[id].readOnly.insert(Units("prototype".utf16))
        heap[id].homeObject = proto
        let definition = ClassDefinition(prototype:proto,derived:derived,environment:frame.environment)
        heap[id].classDefinition = definition
        if code.usesComputedName, case .string(let name) = heap[id].values["name"] {
            definition.pendingComputedName = name
            heap[id].hidden("name",.string([]))
        }
        heap[proto].prototype = parent
        push(cls)
    }

    private func addMember(_ member: ClassMember, to cls: ClassDefinition, constructor: Int, key: Value, isStatic: Bool, isPrivate: Bool) throws {
        let home = isStatic ? constructor : cls.prototype
        let memberKey = try propertyKey(key)
        let spelling = memberKey.functionName
        let privateKey = PrivateName(environment: cls.environment, spelling: spelling)
        let elements = isStatic ? \ClassDefinition.statics : \ClassDefinition.instance
        func closure(_ code: FunctionCode, name: Units) throws -> Value {
            let value = function(code)
            guard let id = objectID(value) else { throw InterpreterFault.invalidProgram }
            heap[id].homeObject = home
            heap[id].hidden("name", .string(name))
            return value
        }
        switch member {
        case .method(let code, let form):
            let prefix = form == .getter ? "get " : form == .setter ? "set " : ""
            let name = Units((prefix + (isPrivate ? "#" : "")).utf16) + spelling
            let value = try closure(code, name: name)
            if isPrivate {
                if form == .data { cls[keyPath: elements].methods[privateKey] = .method(value) }
                else {
                    var pair = Accessor()
                    if case .accessor(let old) = cls[keyPath: elements].methods[privateKey] { pair = old }
                    if form == .getter { pair.getter = value } else { pair.setter = value }
                    cls[keyPath: elements].methods[privateKey] = .accessor(pair)
                }
            } else {
                var desc = PropertyDescriptor(enumerable: false, configurable: true)
                if form == .data { desc.value = value; desc.writable = true }
                else if form == .getter { desc.getter = value } else { desc.setter = value }
                try defineOwn(home, memberKey, desc)
            }
        case .field(let code):
            let fn = try code.map { initializer in
                let function = initializer.updating { $0.fieldName = (isPrivate ? [35] : []) + spelling }
                return try closure(function, name: [])
            }
            cls[keyPath: elements].initializers.append(.field(memberKey, isPrivate ? privateKey : nil, fn))
        case .block(let code):
            let fn = try closure(code, name: [])
            cls.statics.initializers.append(.block(fn))
        }
    }

    private func superConstructor() throws -> Value {
        guard let fn = frame.binding?.function else { throw InterpreterFault.invalidProgram }
        return try objectPrototype(objectValue(fn)).map(objectValue) ?? .null
    }

    private func callSuper(_ parent: Value, _ arguments: [Value]) throws {
        guard let binding = frame.binding, let fn = binding.function, let cls = heap[fn].classDefinition, cls.derived else { throw Problem.js("TypeError") }
        guard isConstructor(parent) else {
            let expression = frame.program.sourceAt[frame.pc-1].map { String(decoding:$0,as:UTF16.self) } ?? "super(...args)"
            throw try typeError(callTargetDescription(parent) + " is not a constructor (evaluating '" + expression + "')")
        }
        try invoke(parent, receiver: .undefined, arguments: arguments, construct: true, newTarget: binding.newTarget)
    }


}

extension JavaScriptRealm {
    private func initializeParameters(_ program: Program, arguments: [Value], enclosingVars: ScopeHandle) throws {
        guard reentries < 32 else { throw Problem.limit("nested parameter evaluation") }
        let outer = frame, saved = callers
        callbackBarriers.append((callbackWatermark,[]))
        defer { callbackBarriers.removeLast() }
        reentries += 1
        suspendedCallStacks.append((saved, outer))
        defer { suspendedCallStacks.removeLast(); frame = outer; callers = saved; reentries -= 1 }
        frame = Frame(realm:activeRealm, executable:ExecutableProgram(program), environment: outer.environment, receiver: outer.receiver,
                      binding: outer.binding, variableEnvironment: enclosingVars,
                      initializingParameters: outer.environment, parameterArguments: arguments)
        callers = []
        try execute()
    }
}

private enum GeneratorState {
    case suspended(Frame, started: Bool), executing, completed
}

extension JavaScriptRealm {
    func installGenerators() {
        let generator = heap.count
        appendObject(HeapObject(prototype: prototypes["%IteratorPrototype%"]))
        prototypes["%GeneratorPrototype%"] = generator
        for name in ["next", "return", "throw"] { heap[generator].hidden(name, builtin("Generator.prototype." + name)) }
        setTag(generator, "Generator")
        let functions = heap.count
        appendObject(HeapObject(prototype: prototypes["Function"]))
        prototypes["GeneratorFunction"] = functions
        heap[functions].hidden("prototype", .object(generator))
        heap[functions].readOnly.insert(Units("prototype".utf16))
        heap[functions].hidden("constructor", builtin("GeneratorFunction"))
        heap[functions].readOnly.insert(Units("constructor".utf16))
        setTag(functions, "GeneratorFunction")
        heap[generator].hidden("constructor", .object(functions))
        heap[generator].readOnly.insert(Units("constructor".utf16))
        if let id = objectID(builtin("GeneratorFunction")) { heap[id].prototype = objectID(builtin("Function")) }
    }

    private func suspendGenerator(_ value: Value) throws {
        guard let id = frame.generatorID, let parent = callers.popLast() else { throw InterpreterFault.invalidProgram }
        generators[id] = .suspended(frame, started: true)
        frame = parent
        push(value)
    }

    func resumeGenerator(_ method: String, receiver: Value, value: Value) throws -> Value {
        guard let id = objectID(receiver), let state = generators[id] else { throw typeError("|this| should be a generator") }
        switch state {
        case .executing: throw Problem.js("TypeError")
        case .completed:
            if method == "throw" { throw GuestThrow(value: value) }
            return iteratorResult(method == "return" ? value : .undefined, done: true)
        case .suspended(let suspended, let started):
            if !started && method != "next" {
                generators[id] = .completed
                if method == "throw" { throw GuestThrow(value: value) }
                return iteratorResult(value, done: true)
            }
            guard reentries < callbackNestingLimit else { throw stackOverflow() }
            reentries += 1
            let outer = frame, saved = callers
            defer { frame = outer; callers = saved; reentries -= 1 }
            callers = [Frame(realm:activeRealm, executable:nativeProgram, environment: rootScope, receiver: .undefined)]
            frame = suspended
            generators[id] = .executing
            do {
                if started {
                    if frame.delegate != nil { frame.delegateInput = (method, value) }
                    else if method == "return" { try resumeReturning(value) }
                    else if method == "throw" {
                        if try !handle(value) { throw GuestThrow(value: value) }
                    } else { push(value) }
                }
                try execute()
                return try popValue()
            } catch {
                generators[id] = .completed
                throw error
            }
        }
    }

    private func delegateYield() throws {
        let it: Iteration
        if let existing = frame.delegate { it = existing }
        else { it = try iteration(popValue(), keys: false) }
        let (method, value) = frame.delegateInput ?? ("next", .undefined)
        frame.delegateInput = nil
        frame.delegate = nil
        guard case .protocolIterator(let iterator, let next) = it.source else { throw InterpreterFault.invalidProgram }
        let fn = try method == "next" ? next : property(iterator, Units(method.utf16))
        if method != "next" && (fn.same(.null) || fn.same(.undefined)) {
            if method == "throw" { try close(it); throw missingDelegateThrow() }
            try resume(.returned(value))
            return
        }
        let result = try invokeCallback(fn, receiver: iterator, arguments: [value])
        guard objectID(result) != nil else { throw typeError("Iterator result interface is not an object.") }
        if try property(result, Units("done".utf16)).booleanValue(in:self) {
            let final = try property(result, Units("value".utf16))
            if method == "return" { try resume(.returned(final)) } else { push(final) }
        } else {
            let yielded = try property(result, Units("value".utf16))
            frame.delegate = it
            frame.pc -= 1
            try suspendGenerator(iteratorResult(yielded, done:false))
        }
    }
}

extension JavaScriptRealm {
    func installAsyncFunctions() {
        let functions = heap.count
        appendObject(HeapObject(prototype: prototypes["Function"]))
        prototypes["AsyncFunction"] = functions
        heap[functions].hidden("constructor", builtin("AsyncFunction"))
        heap[functions].readOnly.insert(Units("constructor".utf16))
        setTag(functions, "AsyncFunction")
        if let id = objectID(builtin("AsyncFunction")) { heap[id].prototype = objectID(builtin("Function")) }
    }

    private func suspendAsync(_ value: Value) throws {
        if let id = frame.generatorID, let gen = asyncGenerators[id] { try awaitGenerator(value, yield: false, id: id, gen: gen); return }
        guard let promise = frame.asyncPromise else { throw InterpreterFault.invalidProgram }
        let awaited = try promiseResolve(builtin("Promise"), value)
        guard let id = objectID(awaited) else { throw InterpreterFault.invalidProgram }
        let suspended = frame
        let producer = heap[promise].promise
        if shellFeatures.asyncStackTrace, let producer, let dependency = heap[id].promise,
           dependency.outcome == nil, producer !== dependency, suspended.calleeID != nil {
            let previous = suspended.pc - 2
            let call: Int?
            if suspended.program.code.indices.contains(previous), case .call = suspended.program.code[previous] {
                call = previous
            } else { call = nil }
            dependency.recordAwait(parent:producer, site:stackLine(suspended, instruction:call))
        }
        try observe(id, roots: { $0.frame(suspended) }) { realm, outcome in
            let saved = realm.frame, callers = realm.callers, previous = realm.resumedPromise
            realm.resumedPromise = producer
            defer { realm.frame = saved; realm.callers = callers; realm.resumedPromise = previous }
            realm.callers = [Frame(realm:realm.activeRealm, executable:realm.nativeProgram, environment: realm.rootScope, receiver: .undefined)]
            realm.frame = suspended
            if outcome.rejected {
                if try !realm.handle(outcome.value) { throw GuestThrow(value: outcome.value) }
            } else { realm.push(outcome.value) }
            try realm.execute()
        }
        guard let parent = callers.popLast() else { throw InterpreterFault.invalidProgram }
        frame = parent
        push(.object(promise))
    }
}

private struct AsyncGeneratorRequest {
    let method: String
    let argument: Value
    let promise: Int
}

private final class AsyncGenerator {
    let realm: Int
    var state: GeneratorState
    var queue: [AsyncGeneratorRequest] = []
    var head = 0
    var runningQueue = false
    init(_ frame: Frame) {
        realm = frame.realm
        state = .suspended(frame, started: false)
    }
}

extension JavaScriptRealm {
    func installAsyncGenerators() {
        let iterators = heap.count
        appendObject(HeapObject(prototype: prototypes["Object"]))
        let asyncIterator = PropertyKey.symbol(.wellKnown("asyncIterator"))
        heap[iterators].set(asyncIterator, builtin("AsyncIterator.prototype.[Symbol.asyncIterator]"))
        heap[iterators].nonEnumerable.insert(asyncIterator)
        prototypes["%AsyncIteratorPrototype%"] = iterators
        let adapter = heap.count
        appendObject(HeapObject(prototype: iterators))
        prototypes["%AsyncFromSyncIteratorPrototype%"] = adapter
        for method in ["next", "return", "throw"] { heap[adapter].hidden(method, builtin("AsyncFromSyncIterator.prototype." + method)) }
        let generators = heap.count
        appendObject(HeapObject(prototype: iterators))
        prototypes["%AsyncGeneratorPrototype%"] = generators
        setTag(generators, "AsyncGenerator")
        for method in ["next", "throw", "return"] { heap[generators].hidden(method, builtin("AsyncGenerator.prototype." + method)) }
        let functions = heap.count
        appendObject(HeapObject(prototype: prototypes["Function"]))
        prototypes["AsyncGeneratorFunction"] = functions
        heap[functions].hidden("prototype", .object(generators))
        heap[functions].readOnly.insert(Units("prototype".utf16))
        heap[functions].hidden("constructor", builtin("AsyncGeneratorFunction"))
        heap[functions].readOnly.insert(Units("constructor".utf16))
        heap[generators].hidden("constructor", .object(functions))
        heap[generators].readOnly.insert(Units("constructor".utf16))
        setTag(functions, "AsyncGeneratorFunction")
        if let id = objectID(builtin("AsyncGeneratorFunction")) { heap[id].prototype = objectID(builtin("Function")) }
    }

    func enqueueGenerator(_ method: String, _ receiver: Value, _ argument: Value) throws -> Value {
        let promise = newPromise()
        guard let p = objectID(promise) else { throw InterpreterFault.invalidProgram }
        guard let id = objectID(receiver), let gen = asyncGenerators[id] else {
            settle(p, PromiseOutcome(value: typeError("|this| should be an async generator").value, rejected: true))
            return promise
        }
        // A completed generator settles next and throw immediately, even when
        // resolving an earlier request has reentered through a then getter.
        if case .completed = gen.state, method != "return" {
            if method == "throw" { settle(p, PromiseOutcome(value:argument, rejected:true)) }
            else { try resolvePromise(p, iteratorResult(.undefined, done:true, realm:gen.realm)) }
            return promise
        }
        gen.queue.append(AsyncGeneratorRequest(method: method, argument: argument, promise: p))
        try runGeneratorQueue(id, gen)
        return promise
    }

    private func completeRequest(_ gen: AsyncGenerator, value: Value, rejected: Bool = false, done: Bool = true) throws {
        guard gen.head < gen.queue.count else { throw InterpreterFault.invalidProgram }
        let promise = gen.queue[gen.head].promise
        gen.head += 1
        if gen.head == gen.queue.count { gen.queue.removeAll(); gen.head = 0 }
        else if gen.head > 1024 && gen.head > gen.queue.count / 2 { gen.queue.removeFirst(gen.head); gen.head = 0 }
        if rejected { settle(promise, PromiseOutcome(value: value, rejected: true)) }
        else { try resolvePromise(promise, iteratorResult(value, done:done, realm:gen.realm)) }
    }

    private func runGeneratorQueue(_ id: Int, _ gen: AsyncGenerator) throws {
        guard !gen.runningQueue else { return }
        gen.runningQueue = true
        defer { gen.runningQueue = false }
        while gen.head < gen.queue.count {
            let request = gen.queue[gen.head]
            switch gen.state {
            case .executing: return
            case .completed:
                if request.method == "return" {
                    gen.state = .executing
                    let pending = try awaitOutcome(request.argument) { realm, outcome in
                        gen.state = .completed
                        try realm.completeRequest(gen, value: outcome.value, rejected: outcome.rejected)
                        try realm.runGeneratorQueue(id, gen)
                    }
                    if pending { return }
                    continue
                }
                try completeRequest(gen, value: request.method == "throw" ? request.argument : .undefined, rejected: request.method == "throw")
            case .suspended(let saved, let started):
                if !started && request.method != "next" { gen.state = .completed; continue }
                gen.state = .executing
                if started && request.method == "return" {
                    let pending = try awaitOutcome(request.argument) { realm, outcome in
                        try realm.driveAsyncGenerator(saved, method: outcome.rejected ? "throw" : "return", argument: outcome.value)
                    }
                    if pending { return }
                    continue
                }
                try driveAsyncGenerator(saved, method: started ? request.method : "start", argument: request.argument)
            }
        }
    }

    @discardableResult
    private func awaitOutcome(_ value: Value, _ reaction: @escaping PromiseReaction) throws -> Bool {
        let wrapper = try captureGuestError { try promiseResolve(builtin("Promise"), value) }
        if wrapper.rejected {
            try reaction(self, wrapper)
            return false
        }
        guard let id = objectID(wrapper.value) else { throw InterpreterFault.invalidProgram }
        try observe(id, reaction)
        return true
    }

    private func driveAsyncGenerator(_ saved: Frame, method: String, argument: Value) throws {
        guard reentries < 32 else { throw Problem.limit("async generator nesting") }
        let outer = frame, parents = callers
        reentries += 1
        defer { frame = outer; callers = parents; reentries -= 1 }
        frame = saved
        callers = [Frame(realm:activeRealm, executable:nativeProgram, environment: rootScope, receiver: .undefined)]
        if frame.forwardingYield {
            frame.forwardingYield = false
            frame.delegateInput = (method, argument)
        } else if method == "return" { try resumeReturning(argument) }
        else if method == "throw" {
            if try !handle(argument) { throw GuestThrow(value: argument) }
        } else if method != "start" { push(argument) }
        try execute()
        if let g = saved.generatorID, let gen = asyncGenerators[g] { try runGeneratorQueue(g, gen) }
    }

    private func awaitGenerator(_ value: Value, yield: Bool, id: Int, gen: AsyncGenerator) throws {
        let saved = frame
        try awaitOutcome(value) { realm, outcome in
            if outcome.rejected || !yield {
                try realm.driveAsyncGenerator(saved, method: outcome.rejected ? "throw" : "next", argument: outcome.value)
            } else {
                // A synchronous then getter may enqueue another request. The
                // generator stays executing until this yield has been settled.
                try realm.completeRequest(gen, value: outcome.value, done: false)
                gen.state = .suspended(saved, started: true)
                try realm.runGeneratorQueue(id, gen)
            }
        }
        guard let parent = callers.popLast() else { throw InterpreterFault.invalidProgram }
        frame = parent
    }
}

extension JavaScriptRealm {
    private func missingDelegateThrow() -> GuestThrow {
        typeError("The iterator, to which yield* delegated iteration, does not have a 'throw' method.")
    }

    private func callAsyncDelegate() throws {
        guard let it = frame.delegate, case .protocolIterator(let iterator, let next) = it.source else { throw InterpreterFault.invalidProgram }
        let (method, value) = frame.delegateInput ?? ("next", .undefined)
        frame.delegateInput = nil
        frame.delegateMethod = method
        let fn = try method == "next" ? next : property(iterator, Units(method.utf16))
        if method != "next" && (fn.same(.null) || fn.same(.undefined)) {
            if method == "return" {
                frame.delegateMethod = "missingReturn"
                frame.delegate = nil
                push(value)
                return
            }
            frame.delegateMethod = "missingThrow"
            let cleanup = try property(iterator, Units("return".utf16))
            guard !cleanup.same(.null), !cleanup.same(.undefined) else { throw missingDelegateThrow() }
            push(try invokeCallback(cleanup, receiver: iterator, arguments: []))
        } else { push(try invokeCallback(fn, receiver: iterator, arguments: [value])) }
    }

    private func receiveAsyncDelegate(again: Int) throws {
        let result = try popValue()
        if frame.delegateMethod == "missingReturn" { try resume(.returned(result)); return }
        guard objectID(result) != nil else { throw typeError("Iterator result interface is not an object.") }
        if frame.delegateMethod == "missingThrow" { throw missingDelegateThrow() }
        let done = try property(result, Units("done".utf16)).booleanValue(in:self)
        let value = try property(result, Units("value".utf16))
        if done {
            frame.delegate = nil
            if frame.delegateMethod == "return" { try resume(.returned(value)) } else { push(value) }
        } else {
            guard let id = frame.generatorID, let gen = asyncGenerators[id] else { throw InterpreterFault.invalidProgram }
            frame.forwardingYield = true
            frame.pc = again
            gen.state = .suspended(frame, started: true)
            try completeRequest(gen, value: value, done: false)
            guard let parent = callers.popLast() else { throw InterpreterFault.invalidProgram }
            frame = parent
        }
    }
}

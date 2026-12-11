enum BindingKind { case mutable, constant, variable, functionName }

indirect enum Instruction {
    case argumentCount
    case forwardRestArguments(slot: Int, skip: Int, original: Instruction)
    case forwardingCall(ForwardingCall, original: Instruction)
    case dispatchSwitch(SwitchTable)
    case typedDotLoop(TypedDotLoop)
    case saveIterationResource(Int?), addResource(asynchronous: Bool), disposeResources(resumeAt: Int)
    case fillLoop(ArrayFillLoop)
    case packedDotLoop(PackedDotLoop)
    case indexedNumericLoop(IndexedNumericLoop)
    case primitiveLoop(PrimitiveLoop)
    case codeUnitAppendLoop(CodeUnitAppendLoop)
    case numericBlock(NumericBlock, original: Instruction)
    case templateObject(TemplateSite)
    case dynamicImport(deferred: Bool), importMeta
    case annexCopy(Units), simpleCatch(Units)
    case enterWith
    case regex(JSRegExp)
    case startAsyncDelegate, callAsyncDelegate, receiveAsyncDelegate(Int)
    case iterateAsync, asyncNext, asyncStep(Int), asyncClose(Int), requireIteratorObject, closeError
    case parameter(Int, rest: Bool)
    case computedKey, swap, storeName(String, GlobalName), skipDefault(Int), patternObject(firstKey: Units?), patternKey
    case patternNext(reference: Bool, rest: Bool), patternProperty(reference: Bool, rest: Bool, builtinPrivate: Units? = nil)
    case shellBuiltinValue(String, Value)
    case awaitValue, yieldValue, yieldDelegate
    case closeIteration, freshIteration, iterate(keys: Bool), advanceIterator(Int)
    case fieldName, invalidCallTarget
    case memberValue(Units, callee: Bool), identifierCallee(String, GlobalName, slot: Int?)
    case indexedValue, indexedReadForUpdate
    case updateIdentifier(String, GlobalName, Int, prefix: Bool, slot: Int?)
    case localValue(String, Units, slot: Int)
    case arithmetic(NumericOperation)
    case push(Value), name(String), bindingReference(String, GlobalName), readIdentifier(String, GlobalName), read, property
    case object, defineProperty(PropertyForm, method: Bool), spreadObject, array, arrayElement(Bool), spreadArray
    case argumentList(Int), appendArgument(spread: Bool)
    case beginClass(FunctionCode, derived: Bool, privateNames: [Units:PrivateKind]), finishClass(String)
    case classElement(ClassMember, isStatic: Bool, isPrivate: Bool)
    case privateProperty(Units), privateIn(Units), superBase(checkThis: Bool), superProperty(baseDistance: Int), prepareSuper, superCall(Int), forwardSuper, bindSuper, newTarget
    case closure(FunctionCode), thisValue, prepareCall, call(Int, construct: Bool), finishReturn
    case jump(Int), jumpIfFalse(Int), duplicate, readForUpdate, discard, update(Int, prefix: Bool)
    case saveHandler(Int?), saveFinally(Int?), removeHandler, runFinally, resumeFinally
    case branch(Int, scopes: Int, handlers: Int)
    case resetBlockLocals([Int])
    case enterBlock([Units: BindingKind], [FunctionCode]), enter([Units: BindingKind]), leave, nextIteration, clearCompletion
    case unary(String), binary(String), assign
    case shortCircuit(String, Int), logicalAssignment(String, Int), optionalBase(Int)
    case initialize(String), complete, raise
}

enum PropertyForm { case data, getter, setter, prototype }

enum NumericOperation: String {
    case add = "+", subtract = "-", multiply = "*", divide = "/", remainder = "%"
    case less = "<", lessEqual = "<=", greater = ">", greaterEqual = ">="
    case bitAnd = "&", bitOr = "|", bitXor = "^", left = "<<", right = ">>", unsignedRight = ">>>"
    case equal = "==", strictEqual = "===", unequal = "!=", strictUnequal = "!=="

    func evaluate(_ a: Double, _ b: Double) -> Value {
        let result = numberResult(a,b)
        switch self {
        case .less, .lessEqual, .greater, .greaterEqual, .equal, .strictEqual, .unequal, .strictUnequal:
            return .bool(result != 0)
        default: return .number(result)
        }
    }

    func numberResult(_ a: Double, _ b: Double) -> Double {
        switch self {
        case .add: a + b
        case .subtract: a - b
        case .multiply: a * b
        case .divide: a / b
        case .remainder: a.truncatingRemainder(dividingBy:b)
        case .bitAnd: Double(Int32(bitPattern:uint32(a) & uint32(b)))
        case .bitOr: Double(Int32(bitPattern:uint32(a) | uint32(b)))
        case .bitXor: Double(Int32(bitPattern:uint32(a) ^ uint32(b)))
        case .left: Double(Int32(bitPattern:uint32(a) << (uint32(b) & 31)))
        case .right: Double(Int32(bitPattern:uint32(a)) >> (uint32(b) & 31))
        case .unsignedRight: Double(uint32(a) >> (uint32(b) & 31))
        case .less: a < b ? 1 : 0
        case .lessEqual: a <= b ? 1 : 0
        case .greater: a > b ? 1 : 0
        case .greaterEqual: a >= b ? 1 : 0
        case .equal, .strictEqual: a == b ? 1 : 0
        case .unequal, .strictUnequal: a != b ? 1 : 0
        }
    }
}

final class FunctionPreparation {
    // Only the two primitive data properties are shared. Swift separates
    // their storage on the first descriptor change to an individual closure.
    var initialProperties: (name: Units, values: PropertyStorage)?
    static let attributes: Set<PropertyKey> = [.string(Units("name".utf16)),.string(Units("length".utf16))]
    private(set) var inlineCallback: InlineCallback?
    // Registration is a property of the immutable function code. A link
    // owns no closure, environment or receiver from the guest heap.
    var linkedRegisterEntry = false
    private var triedRegisters = false
    private(set) var registerFunction: RegisterFunction?

    func prepareRegisters(_ fn: FunctionCode) {
        guard !triedRegisters else { return }
        triedRegisters = true
        registerFunction = RegisterFunction(fn)
        if registerFunction?.startsWithCapture == true { inlineCallback = InlineCallback(fn) }
    }

    // Only the yield* consumer can enter a freshly created generator
    // directly. Ordinary generator calls must wait for next().
    private var triedDelegate = false
    private(set) var delegatedBody: RegisterFunction?
    func prepareDelegate(_ fn: FunctionCode) {
        guard !triedDelegate else { return }
        triedDelegate = true
        delegatedBody = RegisterFunction(fn,delegated:true)
    }

    private var triedLoop = false
    private(set) var generatorLoop: RegisterFunction?
    func prepareGeneratorLoop(_ fn: FunctionCode) {
        guard !triedLoop else { return }
        triedLoop = true
        generatorLoop = RegisterFunction(fn, generatorLoop:true)
    }

    private var triedProjection = false
    private var projection: ForwardingCall.Projection?
    func receiverProjection(_ function: FunctionCode) -> ForwardingCall.Projection? {
        if !triedProjection {
            triedProjection = true
            let code = function.body.code
            if !function.arrow, case .forwardingCall(let call,_) = code.first,
               call.callPC+1 < code.count, case .finishReturn = code[call.callPC+1] {
                projection = call.projection(captures:[:])
            }
        }
        return projection
    }

    private var relayParameter: Int?
    private var relayProgram: RegisterFunction?

    // Limit specialization to one callback position per function. A different
    // position executes the ordinary bytecode.
    func relay(for fn: FunctionCode, parameter: Int) -> RegisterFunction? {
        if relayParameter == nil {
            relayParameter = parameter
            relayProgram = RegisterFunction(fn,relayParameter:parameter)
        }
        return relayParameter == parameter ? relayProgram : nil
    }

    var triedCallbackEntry = false
    var callbackEntry: RegisterFunction?
    var called = false
    var constructed = false
}

// Activations share a function's immutable instructions and source maps.
final class ExecutableProgram {
    let contents: Program
    private var memberSites: [HeapStorage.MemberSite?] = []

    func memberSite(at pc: Int, key: Units) -> HeapStorage.MemberSite {
        if memberSites.isEmpty { memberSites = Array(repeating:nil,count:contents.code.count) }
        if let site = memberSites[pc] { return site }
        let site = HeapStorage.MemberSite(key)
        memberSites[pc] = site
        return site
    }

    init(_ program: Program = Program()) { contents = program }
}

// A register call or a new closure needs one reference to the compiled
// function. Keep names immutable too: evaluating the same computed key twice
// can produce distinct names, while both functions still share their code.
final class FunctionCode {
    struct Attributes {
        var name: String
        var source: Slice<Units>
        var constructible: Bool
        var inferredName: Units?
        var usesComputedName = false
        var bindsName = false
        var fieldName: Units?
    }
    private let attributes: Attributes
    let preparation: FunctionPreparation
    let parameters: Parameters
    let executable: ExecutableProgram
    let arrow, generator, asynchronous, fieldInitializer: Bool

    init(name: String, source: Slice<Units>, parameters: Parameters, executable: ExecutableProgram,
         arrow: Bool, generator: Bool = false, asynchronous: Bool = false,
         fieldInitializer: Bool = false, constructible: Bool) {
        attributes = Attributes(name:name,source:source,constructible:constructible)
        preparation = FunctionPreparation()
        self.parameters = parameters
        self.executable = executable
        self.arrow = arrow
        self.generator = generator
        self.asynchronous = asynchronous
        self.fieldInitializer = fieldInitializer
    }

    private init(_ original: FunctionCode, _ attributes: Attributes) {
        self.attributes = attributes
        preparation = original.preparation
        parameters = original.parameters
        executable = original.executable
        arrow = original.arrow
        generator = original.generator
        asynchronous = original.asynchronous
        fieldInitializer = original.fieldInitializer
    }

    func updating(_ edit: (inout Attributes) -> Void) -> FunctionCode {
        var copy = attributes
        edit(&copy)
        return FunctionCode(self,copy)
    }

    var body: Program { _read { yield executable.contents } }
    var name: String { attributes.name }
    var source: Slice<Units> { attributes.source }
    var inferredName: Units? { attributes.inferredName }
    var usesComputedName: Bool { attributes.usesComputedName }
    var bindsName: Bool { attributes.bindsName }
    var fieldName: Units? { attributes.fieldName }
    var constructible: Bool { attributes.constructible }
}

final class ScriptSource {
    let units: Units
    let name: String
    init(_ units: Units, name: String) { self.units = units; self.name = name }

    private lazy var lineStarts: [Int] = {
        var starts = [0]
        for (i, unit) in units.enumerated() where isLineEnd(unit) {
            if unit == 10 && i > 0 && units[i - 1] == 13 { starts[starts.count - 1] = i + 1 }
            else { starts.append(i + 1) }
        }
        return starts
    }()

    func location(_ offset: Int) -> (line: Int, column: Int) {
        var low = 0, high = lineStarts.count
        while low + 1 < high {
            let mid = low + (high - low) / 2
            if lineStarts[mid] <= offset { low = mid } else { high = mid }
        }
        return (low + 1, offset - lineStarts[low] + 1)
    }
}

struct Program {
    var code: [Instruction] = []
    var bindings: [Units: BindingKind] = [:]
    var declarations: [FunctionCode] = []
    var annexDeclarations: [Int: Units] = [:]
    var optionalTargets: Set<Int> = []
    var callTargets: Set<Int> = []
    var sourceAt: [Int:Slice<Units>] = [:]
    var offsets: [Int] = []
    var source: ScriptSource?
    var topLevelName = "global code"
    var calleeAt: [Int:Slice<Units>] = [:]
    var tailCalls: Set<Int> = []
    var forwardsRest = false
    var needsArgumentsObject = true
    var generatorLoopEligible = false
    var activation: SimpleActivation?
    var callbackPredicate: CallbackPredicate?
    var construction: ObjectConstruction?
    var guardedReturn: GuardedReturn?
    var scalarFunction: ScalarFunction?
    struct ReceiverComparison {
        let field: HeapStorage.MemberSite
        let binding: ScopeStorage.ReadSite
        let property: HeapStorage.MemberSite
        let negated: Bool

        init?(_ code: [Instruction], activation: SimpleActivation) {
            guard code.count >= 11, case .thisValue = code[0],
                  case .memberValue(let field,false) = code[1], case .indexedValue = code[2], case .read = code[3],
                  case .readIdentifier(_,let site) = code[4], case .read = code[5], activation.kinds[site.key] == nil,
                  case .memberValue(let property,false) = code[6], case .indexedValue = code[7], case .read = code[8],
                  case .arithmetic(let op) = code[9], case .finishReturn = code[10] else { return nil }
            switch op {
            case .equal, .strictEqual: negated = false
            case .unequal, .strictUnequal: negated = true
            default: return nil
            }
            self.field = HeapStorage.MemberSite(field)
            self.binding = ScopeStorage.ReadSite(site.key)
            self.property = HeapStorage.MemberSite(property)
        }
    }

    var receiverComparison: ReceiverComparison?
    var returnedReceiverField: Units?
    var localDateFunction: LocalDateFunction?
    var numericObjectFunction: NumericObjectFunction?
    var capturedNumberFunction: (key: Units, function: NumericFunction)?

    // Code preparation, parameter evaluation, generators and native return
    // plans may finish or throw before an ordinary activation replaces its caller.
    var canEnterTailCallee: Bool {
        strict && activation != nil && declarations.isEmpty && guardedReturn == nil && scalarFunction == nil
            && numericObjectFunction == nil && localDateFunction == nil && capturedNumberFunction == nil
    }

    mutating func prepareReads() {
        branchSites.removeAll()
        // Keep the read instruction in place for branches targeting it directly.
        // Straight-line execution can resolve the name and read it in one step.
        for i in code.indices.dropLast() {
            if case .name(let name) = code[i] {
                switch code[i + 1] {
                case .read:
                    let key = Units(name.utf16)
                    if let slot = activation?.slots[key] { code[i] = .localValue(name,key,slot:slot) }
                    else { code[i] = .readIdentifier(name,GlobalName(key)) }
                case .prepareCall:
                    let key = Units(name.utf16)
                    code[i] = .identifierCallee(name,GlobalName(key),slot:activation?.slots[key])
                case .update(let delta, let prefix):
                    let key = Units(name.utf16)
                    let slot = activation?.writableSlot(for:key)
                    code[i] = .updateIdentifier(name,GlobalName(key),delta,prefix:prefix,slot:slot)
                default:
                    let key = Units(name.utf16)
                    code[i] = .bindingReference(name, GlobalName(key, writableLocalSlot:activation?.writableSlot(for:key)))
                }
            } else if case .storeName(let name, let site) = code[i], let slot = activation?.writableSlot(for:site.key) {
                code[i] = .storeName(name, GlobalName(site.key, writableLocalSlot:slot))
            } else if case .binary(let name) = code[i], let op = NumericOperation(rawValue:name) {
                code[i] = .arithmetic(op)
            } else if case .property = code[i] {
                switch code[i + 1] {
                case .read: code[i] = .indexedValue
                case .readForUpdate: code[i] = .indexedReadForUpdate
                default: break
                }
            } else if case .push(.string(let key)) = code[i], case .property = code[i + 1], i + 2 < code.count {
                switch code[i + 2] {
                case .read: code[i] = .memberValue(key, callee:false)
                case .prepareCall: code[i] = .memberValue(key, callee:true)
                default: break
                }
            }
        }
    }

    // Prove that every use of the implicit binding reads its own length.
    // Keep all intervening instructions available at their original jump targets.
    private mutating func prepareArgumentCounts(_ parameters: Parameters) -> Bool {
        guard parameters.simple, !parameters.names.contains("arguments"),
              bindings["arguments"] == nil, declarations.isEmpty, annexDeclarations.isEmpty else { return false }
        var sites: [Int] = []
        for (pc, instruction) in code.enumerated() {
            switch instruction {
            case .name("arguments"):
                guard pc + 4 < code.count, case .read = code[pc+1],
                      case .push(.string(let key)) = code[pc+2], key == Units("length".utf16),
                      case .property = code[pc+3], case .read = code[pc+4] else { return false }
                sites.append(pc)
            case .name("eval"), .initialize("arguments"), .storeName("arguments",_):
                return false
            case .enterBlock(let locals, let functions):
                guard locals["arguments"] == nil, functions.isEmpty else { return false }
            case .enter(let locals):
                guard locals["arguments"] == nil else { return false }
            case .name, .read, .storeName, .initialize, .push, .property, .call, .prepareCall,
                 .thisValue, .array, .arrayElement, .object, .binary, .unary, .assign,
                 .complete, .finishReturn, .jump, .jumpIfFalse, .shortCircuit,
                 .clearCompletion, .discard, .leave, .duplicate, .readForUpdate, .update:
                break
            default: return false
            }
        }
        guard !sites.isEmpty else { return false }
        for pc in sites { code[pc] = .argumentCount }
        return true
    }

    mutating func finishFunction(_ parameters: Parameters, synchronous: Bool, generator: Bool = false, ownArguments: Bool = true) {
        // An arrow resolves arguments in its enclosing function. Its completed
        // body includes nested arrows, direct eval and parameter initializers.
        needsArgumentsObject = !parameters.hasOnlyNamedParameters || code.contains { op in
            switch op {
            case .name(let name), .readIdentifier(let name, _), .storeName(let name, _),
                 .bindingReference(let name, _), .identifierCallee(let name, _, _),
                 .updateIdentifier(let name, _, _, _, _), .localValue(let name, _, _):
                return name == "arguments" || name == "eval"
            case .forwardSuper, .beginClass: return true
            case .closure(let function): return function.arrow && function.body.needsArgumentsObject
            default: return false
            }
        }
        if needsArgumentsObject, ownArguments, synchronous, prepareArgumentCounts(parameters) {
            needsArgumentsObject = false
        }
        if parameters.hasOnlyNamedParameters && !needsArgumentsObject && annexDeclarations.isEmpty {
            let blocks = synchronous || generator ? UncapturedBlocks(self,parameters:parameters,generator:generator) : nil
            generatorLoopEligible = generator && blocks != nil
            let layout = SimpleActivation(parameters:parameters,bindings:blocks?.bindings ?? bindings)
            activation = layout
            blocks?.apply(to:&code,layout:layout)
        }
        prepareReads()
        if strict, synchronous, declarations.isEmpty, let activation, let slot = activation.restSlot,
           case .name(let rest) = parameters.rest, bindings[Units(rest.utf16)] == nil {
            prepareRestForwarding(rest, slot:slot, skip:activation.parameterSlots.count)
        }
        if strict, synchronous, let activation, declarations.isEmpty {
            callbackPredicate = CallbackPredicate(code,layout:activation)
        }
        if synchronous, parameters.simple, let activation, declarations.isEmpty {
            if case .bindingReference(_,let site) = code.first, activation.kinds[site.key] == nil,
               let function = NumericFunction(code,parameters:parameters,layout:activation,capturing:site.key) {
                capturedNumberFunction = (site.key,function)
            }
            // A direct construction always receives a fresh object, even in
            // non-strict code. Factories still require strict bindings.
            construction = ObjectConstruction(code,layout:activation,strict:strict)
            guardedReturn = GuardedReturn(code,layout:activation)
            if parameters.simple && parameters.names.isEmpty {
                receiverComparison = ReceiverComparison(code,activation:activation)
            }
            if parameters.simple && parameters.names.isEmpty, code.count >= 5,
               case .thisValue = code[0], case .memberValue(let key,false) = code[1],
               case .indexedValue = code[2], case .read = code[3], case .finishReturn = code[4] {
                returnedReceiverField = key
            }
            numericObjectFunction = NumericObjectFunction(code,parameters:parameters,layout:activation)
            scalarFunction = ScalarFunction(code,parameters:parameters,layout:activation)
            if scalarFunction == nil { localDateFunction = LocalDateFunction(code,layout:activation,parameters:parameters) }
        }
        if synchronous, activation != nil { prepareNumericBlocks() }
        guard strict && synchronous else { return }
        var returnsValue = Set<Int>()
        for i in code.indices.reversed() {
            switch code[i] {
            case .finishReturn: returnsValue.insert(i)
            case .read where returnsValue.contains(i + 1): returnsValue.insert(i)
            case .jump(let target) where returnsValue.contains(target): returnsValue.insert(i)
            case .call(_, construct: false) where returnsValue.contains(i + 1): tailCalls.insert(i)
            default: break
            }
        }
        if parameters.simple, declarations.isEmpty, let activation,
           let forwarding = ForwardingCall(code,tails:tailCalls,layout:activation) {
            code[0] = .forwardingCall(forwarding,original:code[0])
        }
    }

    // No nested environment, eval, closure or binding reference may expose
    // the rest object. Retain the original instructions at all branch targets.
    private mutating func prepareRestForwarding(_ rest: String, slot: Int, skip: Int) {
        var sites: [Int] = []
        for (pc, instruction) in code.enumerated() {
            switch instruction {
            case .localValue(let name, _, let index):
                if name == rest {
                    guard index == slot, pc + 2 < code.count, case .read = code[pc+1],
                          case .appendArgument(true) = code[pc+2] else { return }
                    sites.append(pc)
                }
            case .bindingReference(let name, _), .readIdentifier(let name, _),
                 .identifierCallee(let name, _, _), .name(let name), .initialize(let name):
                if name == rest || name == "eval" { return }
            case .argumentList, .appendArgument, .call, .prepareCall, .push, .read, .thisValue,
                 .property, .memberValue, .indexedValue, .assign, .jump, .jumpIfFalse,
                 .finishReturn, .clearCompletion, .discard, .complete, .unary, .arithmetic:
                break
            default: return
            }
        }
        guard !sites.isEmpty else { return }
        for pc in sites { code[pc] = .forwardRestArguments(slot:slot, skip:skip, original:code[pc]) }
        forwardsRest = true
    }

    private mutating func prepareNumericBlocks() {
        var lower = code.count
        var starts: [Int] = []
        var repeatEdges: [Int:Int] = [:]
        for i in code.indices.reversed() {
            if case .jump(let target) = code[i], target < i {
                lower = min(lower,target)
                if i > 0, case .jumpIfFalse(let exit) = code[i-1], exit == i+1 { repeatEdges[target] = i }
            }
            if let edge = repeatEdges[i], let loop = TypedDotLoop(code,head:i,edge:edge) {
                code[i] = .typedDotLoop(loop)
                continue
            }
            if let edge = repeatEdges[i], let loop = PrimitiveLoop(code,repeatAt:i,backEdge:edge) {
                code[i] = .primitiveLoop(loop)
                continue
            }
            if case .jump(let body) = code[i], body > i, let loop = PackedDotLoop(code,branch:i) {
                code[i] = .packedDotLoop(loop)
            } else if case .jump(let body) = code[i], body > i, let loop = IndexedNumericLoop(code,branch:i) {
                code[i] = .indexedNumericLoop(loop)
            } else if case .jump(let body) = code[i], body > i, let loop = CodeUnitAppendLoop(code,branch:i) {
                code[i] = .codeUnitAppendLoop(loop)
            } else if case .jump(let body) = code[i], body > i, let loop = PrimitiveLoop(code,branch:i) {
                code[i] = .primitiveLoop(loop)
            }
            if i >= lower, case .bindingReference = code[i] { starts.append(i) }
        }
        var end = 0
        for start in starts.reversed() where start >= end {
            if let block = NumericBlock(code,at:start) {
                code[start] = .numericBlock(block,original:code[start])
                end = block.end
            }
        }
    }
    var strict = false
    var strictDirective = false
    var strictRegions: [Range<Int>] = []
    var origin: String?
    var branchSites: [(pc: Int, destinationDepth: Int)] = []
    var moduleInfo = ModuleInfo()
    var topLevelAwait = false
}

struct Parser {
    private let shellBuiltinRealm: Int?
    private let explicitResources: Bool
    private let deferredImports: Bool
    private let moduleGoal: Bool
    private var exportingDeclaration = false
    private var lexer: Lexer
    private var current: Lexeme
    private var program = Program()
    private var functionDepth = 0
    private var asyncBody = false
    private var parsingFormals = false
    private var parsingArrowFormals = false
    private var allowIn = true
    private var generatorBody = false
    private var allowsSuper = false
    private var allowsSuperCall = false
    private var initializer = false
    private var staticBlock = false
    private var newTargetAllowed = false
    private var privateUses: [Set<Units>] = []
    private let enclosingPrivate: Set<Units>
    private var statementDepth = 0
    private struct Block {
        let branchCount: Int
        var shallowestBranch = Int.max
        var lexical: [Units: BindingKind] = [:]
        var forbiddenLexical: Set<Units> = []
        var functions: [FunctionCode] = []
        var varNames: Set<Units> = []
        var catchName: Units?
        var ownCopies: [Int: Units] = [:]
        var nestedCopies: [Int: Units] = [:]
    }
    private struct Control {
        var breaks: [Int] = []
        var continues: [Int] = []
        let scopes: Int
        let handlers: Int
        let loop: Bool
        var labels: Set<Units> = []
        var labelOnly = false
    }
    private var blocks: [Block] = []
    private var controls: [Control] = []
    private var handlers = 0

    init(_ source: Units, strict: Bool = false, privateNames: Set<Units> = [], superProperty: Bool = false,
         superCall: Bool = false, newTarget: Bool = false, inInitializer: Bool = false, module: Bool = false, origin: String? = nil, sourceName: String? = nil, initialHTMLClose: Bool = true, nestingLimit: Int = 16, hasParserStackSpace: (() -> Bool)? = nil, explicitResources: Bool = false, deferredImports: Bool = false, shellBuiltinRealm: Int? = nil) throws {
        self.shellBuiltinRealm = shellBuiltinRealm
        self.explicitResources = explicitResources
        self.deferredImports = deferredImports
        self.nestingLimit = nestingLimit
        self.hasParserStackSpace = hasParserStackSpace
        moduleGoal = module
        program.origin = origin
        program.source = ScriptSource(source, name: sourceName ?? origin ?? "")
        if module { program.topLevelName = "module code" }
        asyncBody = module
        enclosingPrivate = privateNames
        allowsSuper = superProperty
        allowsSuperCall = superCall
        newTargetAllowed = newTarget
        initializer = inInitializer
        program.strict = strict || module
        var lexer = Lexer(source, module: module, initialHTMLClose: initialHTMLClose, shellBuiltin:shellBuiltinRealm != nil)
        current = try lexer.next()
        self.lexer = lexer
    }

    private var diagnostic: (String, Int)?
    var syntaxDiagnostic: (message: String, line: Int) {
        let offset = diagnostic?.1 ?? current.start
        let line = program.source?.location(offset).line ?? 1
        return (diagnostic?.0 ?? unexpectedToken, line)
    }

    private var invalidRegexLookahead: Lexeme?
    var inspectorSyntaxDiagnostic: (SyntaxRecovery, String, Range<Int>) {
        if let token = invalidRegexLookahead {
            let kind: SyntaxRecovery = token.token == .end ? .recoverable : .irrecoverable
            return (kind, syntaxDiagnostic.message, token.start..<token.end)
        }
        if let error = lexer.tokenFailure {
            return (error.kind, syntaxDiagnostic.message, error.start..<error.end)
        }
        let start = diagnostic?.1 ?? current.start
        if start == previousStart && start != current.start {
            return (.irrecoverable, syntaxDiagnostic.message, start..<previousEnd)
        }
        let kind: SyntaxRecovery = current.token == .end && start == current.start ? .recoverable : .irrecoverable
        return (kind, syntaxDiagnostic.message, start..<(start == current.start ? current.end : start))
    }

    private var unexpectedToken: String {
        switch current.token {
        case .invalid(let message): return message
        case .end: return "Unexpected end of script"
        case .word(let word), .escapedKeyword(let word):
            if word == "enum" { return "Unexpected use of reserved word 'enum'" }
            if program.strict && ["static","implements","interface","package","private","protected","public"].contains(word) {
                return "Unexpected use of reserved word '" + word + "' in strict mode"
            }
            return (Self.reserved.contains(word) ? "Unexpected keyword '" : "Unexpected identifier '") + word + "'"
        case .number: return "Unexpected number '" + String(decoding:lexer.source(current.start,current.end),as:UTF16.self) + "'"
        case .string: return "Unexpected string literal " + String(decoding:lexer.source(current.start,current.end),as:UTF16.self)
        default: return "Unexpected token '" + String(decoding:lexer.source(current.start,current.end),as:UTF16.self) + "'"
        }
    }

    private mutating func syntax(_ message: String, at offset: Int? = nil) -> Problem {
        diagnostic = (message, offset ?? current.start)
        return .js("SyntaxError")
    }

    private var previousStart = 0
    private var previousEnd = 0
    private mutating func advance() throws {
        if case .invalid(let message) = current.token { throw syntax(message) }
        if current.legacyLiteral && program.strict { throw Problem.js("SyntaxError") }
        previousStart = current.start
        previousEnd = current.end
        current = try lexer.next()
    }

    private mutating func accept(_ symbol: String) throws -> Bool {
        guard current.token == .symbol(symbol) else { return false }
        try advance()
        return true
    }

    private mutating func expect(_ symbol: String) throws {
        guard try accept(symbol) else { throw Problem.js("SyntaxError") }
    }

    // The recursive parser also runs on Swift worker threads, which have smaller
    // native stacks than the command-line main thread. Include every grammar layer.
    private let nestingLimit: Int
    private let hasParserStackSpace: (() -> Bool)?
    private func checkDepth(_ depth: Int) throws {
        guard depth <= nestingLimit, hasParserStackSpace?() != false else { throw Problem.limit("parser nesting limit") }
    }

    static let reserved = Set("""
        break case catch class const continue debugger default delete do else export extends false finally
        for function if import in instanceof new null return super switch this throw true try typeof var
        void while with
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    private var containsTemplateSite = false

    // Only indirect eval starts in a fixed, non-strict global context. Parse
    // each declaration name normally and exclude strict-mode restricted names.
    // A matching suffix includes the parameters, body and exact end of input.
    mutating func parseIndirectEval(using cache: EvalDeclarationCache) throws -> Program {
        guard current.token == .word("function"), current.start == 0,
              let source = program.source else { return try parse() }
        var header = self
        guard (try? header.advance()) != nil else { return try parse() }
        let start = header.current.start
        guard let name = try? header.identifier(), header.current.token == .symbol("("),
              name != "yield", name != "await", name != "eval", name != "arguments" else { return try parse() }
        let range = start..<header.previousEnd
        let context = EvalDeclarationCache.Context(origin:program.origin.map { Units($0.utf16) },limit:nestingLimit,
                                                  resources:explicitResources,deferred:deferredImports)
        if let code = cache.lookup(source.units,nameRange:range,context:context) {
            let fn = FunctionCode(name:name,source:source.units[...],parameters:code.parameters,
                                  executable:code.executable,arrow:false,constructible:true)
            try declareFunction(fn)
            cache.insert(fn,nameRange:range,context:context)
            program.prepareReads()
            return program
        }
        let parsed = try parse()
        // Each parse containing a tagged template needs its own site objects,
        // including when the tag occurs inside a nested function.
        if !containsTemplateSite, parsed.declarations.count == 1, let fn = parsed.declarations.first,
           fn.source.startIndex == 0, fn.source.endIndex == source.units.count,
           !fn.generator, !fn.asynchronous, !fn.arrow, fn.constructible {
            cache.insert(fn,nameRange:range,context:context)
        }
        return parsed
    }

    mutating func parse() throws -> Program {
        try statements(untilBrace: false, directives: true)
        if moduleGoal {
            for item in program.moduleInfo.exports.values {
                if case .local(let key) = item, program.bindings[key] == nil {
                    throw syntax("Exported binding '\(String(decoding:key,as:UTF16.self))' needs to refer to a top-level declared variable.")
                }
            }
        }
        program.prepareReads()
        return program
    }

    private struct StatementList {
        var directives: Bool
        var legacyDirective = false
        var cleanup: Int?
        var asynchronous = false
    }

    private mutating func statements(untilBrace: Bool, directives: Bool) throws {
        var list = StatementList(directives:directives)
        // A plain block needs only its lexical scope and the enclosing list's
        // continuation. Nested declarations need no recursive Swift calls here.
        var parents: [(StatementList,Int)] = []
        while true {
            if current.token == .end || current.token == .symbol("}") {
                if let cleanup = list.cleanup { finishResources(cleanup,asynchronous:list.asynchronous) }
                if let (outer,scope) = parents.popLast() {
                    try expect("}")
                    try closeScope(scope,allowElision:true)
                    list = outer
                    continue
                }
                if current.token == .symbol("}") && !untilBrace { throw Problem.js("SyntaxError") }
                return
            }
            if try accept("{") {
                list.directives = false
                if try accept("}") { continue }
                guard parents.count < 65_536 else { throw Problem.limit("block nesting") }
                parents.append((list,openScope()))
                list = StatementList(directives:false)
                continue
            }
            let start = current
            let index = program.code.count
            if explicitResources, let async = try startsResourceDeclaration() {
                guard untilBrace || !parents.isEmpty || functionDepth > 0 || moduleGoal else {
                    throw syntax("'using' declaration is not allowed at the top level of a script or eval")
                }
                guard !async || asyncBody else { throw Problem.js("SyntaxError") }
                if list.cleanup == nil { list.cleanup = emit(.saveFinally(nil)); handlers += 1 }
                if async { try advance(); list.asynchronous = true }
                try declaration(resource:async)
                try terminator()
            } else { try statement() }
            if list.directives, case .string = start.token, program.code.count == index + 2 {
                list.legacyDirective = list.legacyDirective || start.legacyLiteral
                if start.exactUseStrict {
                    if list.legacyDirective { throw Problem.js("SyntaxError") }
                    program.strict = true
                    program.strictDirective = true
                }
            } else { list.directives = false }
        }
    }

    private func startsResourceDeclaration() throws -> Bool? {
        let async = current.token == .word("await")
        guard async || current.token == .word("using"),
              current.end - current.start == 5 else { return nil }
        var look = lexer
        if async {
            let token = try look.next()
            guard !token.newlineBefore, token.token == .word("using"), token.end - token.start == 5 else { return nil }
        }
        let binding = try look.next()
        guard !binding.newlineBefore, case .word(let word) = binding.token, !Self.reserved.contains(word) else { return nil }
        return async
    }

    private mutating func finishResources(_ cleanup: Int, asynchronous: Bool, iteration: Bool = false) {
        emit(.runFinally)
        let skip = emit(.jump(0))
        program.code[cleanup] = iteration ? .saveIterationResource(program.code.count) : .saveFinally(program.code.count)
        let end = emit(.disposeResources(resumeAt:0))
        if asynchronous { emit(.awaitValue); emit(.discard) }
        program.code[end] = .disposeResources(resumeAt:program.code.count)
        emit(.resumeFinally)
        program.code[skip] = .jump(program.code.count)
        handlers -= 1
    }

    private mutating func terminator(afterClassField: Bool = false, expectation: String? = nil) throws {
        if try accept(";") || current.newlineBefore || current.token == .end || current.token == .symbol("}") { return }
        if let expectation { throw expectedModuleToken(expectation) }
        throw syntax(unexpectedToken + (afterClassField ? ". Expected a ';' following a class field." : ""))
    }

    @discardableResult private mutating func emit(_ op: Instruction, at offset: Int? = nil) -> Int {
        let index = program.code.count
        if moduleGoal && functionDepth == 0 {
            switch op { case .awaitValue, .iterateAsync: program.topLevelAwait = true; default: break }
        }
        program.code.append(op)
        program.offsets.append(offset ?? previousStart)
        return index
    }

    private mutating func openScope() -> Int {
        blocks.append(Block(branchCount:program.branchSites.count))
        return emit(.enter([:]))
    }

    private mutating func finishBlock() throws -> Block {
        guard let scope = blocks.popLast() else { throw InterpreterFault.invalidProgram }
        if let parent = blocks.indices.last, scope.shallowestBranch < blocks[parent].shallowestBranch {
            blocks[parent].shallowestBranch = scope.shallowestBranch
        }
        var copies = scope.ownCopies
        for (pc, name) in scope.nestedCopies where scope.lexical[name] == nil || name == scope.catchName {
            copies[pc] = name
        }
        if !copies.isEmpty {
            if blocks.isEmpty { program.annexDeclarations.merge(copies) { _, new in new } }
            else { blocks[blocks.count-1].nestedCopies.merge(copies) { _, new in new } }
        }
        return scope
    }

    private mutating func closeScope(_ index: Int, allowElision: Bool = false) throws {
        let scope = try finishBlock()
        // Breaks targeting this switch land at its closing instruction. Only
        // branches to an outer control need a smaller environment unwind.
        let crosses = scope.shallowestBranch <= blocks.count
        let branches = program.branchSites.dropFirst(scope.branchCount)
        if allowElision && scope.lexical.isEmpty && scope.functions.isEmpty && (!crosses || branches.count <= 32) {
            if crosses {
                for site in branches where site.destinationDepth <= blocks.count {
                    guard case .branch(let target, let count, let handlers) = program.code[site.pc], count > 0 else {
                        throw InterpreterFault.invalidProgram
                    }
                    program.code[site.pc] = .branch(target, scopes:count-1, handlers:handlers)
                }
            }
            program.code[index] = .jump(index+1)
            return
        }
        program.code[index] = .enterBlock(scope.lexical, scope.functions)
        emit(.leave)
    }

    private mutating func block(excluding forbidden: Set<Units> = []) throws {
        try expect("{")
        if try accept("}") { return }
        let scope = openScope()
        blocks[blocks.count - 1].forbiddenLexical = forbidden
        try statements(untilBrace: true, directives: false)
        try expect("}")
        try closeScope(scope,allowElision:true)
    }

    private mutating func nestedStatement(annexBFunction: Bool = false) throws {
        switch current.token {
        case .word("class"), .word("const"): throw Problem.js("SyntaxError")
        case .word("let") where current.end - current.start == 3:
            var look = lexer
            let after = try look.next()
            if after.token == .symbol("[") { throw Problem.js("SyntaxError") }
            if !program.strict {
                try sequence(); emit(.complete); try terminator()
                return
            }
            throw Problem.js("SyntaxError")
        case .word("function"):
            if program.strict { throw syntax("Function declarations are only allowed inside blocks or switch statements in strict mode.") }
            if !annexBFunction {
                throw syntax(unexpectedToken + ". Function declarations are only allowed inside block statements or at the top level of a program.")
            }
            var look = lexer
            let next = try look.next()
            if next.token == .symbol("*") {
                throw syntax("Unexpected token '*'. Cannot use generator function declaration in single-statement context.",at:next.start)
            }
            let scope = openScope()
            try statement(labelledFunction: false)
            try closeScope(scope)
            return
        case .word("async") where try startsAsyncFunction():
            try advance()
            throw syntax(unexpectedToken + ". Cannot use async function declaration in single-statement context.")
        default: break
        }
        try statement(labelledFunction: false)
    }

    private mutating func condition() throws {
        try expect("(")
        try sequence()
        try expect(")")
    }

    private mutating func statement(labelledFunction: Bool = true) throws {
        statementDepth += 1
        defer { statementDepth -= 1 }
        try checkDepth(statementDepth + functionDepth + expressionDepth)
        var labels: Set<Units> = []
        while case .word(let name) = current.token, !Self.reserved.contains(name) {
            var look = lexer
            guard try look.next().token == .symbol(":") else { break }
            if name == "await" && (moduleGoal && functionDepth == 0 || staticBlock || asyncBody) {
                throw syntax(staticBlock ? "Unexpected identifier 'await'. Cannot use 'await' within static block." : "Cannot use 'await' as a label in an async function.")
            }
            if name == "yield" && (program.strict || generatorBody) {
                throw syntax("Cannot use 'yield' as a label in " + (program.strict ? "strict mode." : "a generator function."))
            }
            let key = Units(name.utf16)
            try consumeLabel(name)
            try expect(":")
            if !labels.insert(key).inserted { throw syntax(unexpectedToken + ". Attempted to redeclare the label '" + name + "'.") }
            if controls.contains(where: { $0.labels.contains(key) }) { throw syntax(unexpectedToken + ". Cannot find scope for the label '" + name + "'.") }
        }
        if !labels.isEmpty {
            if [.word("for"), .word("while"), .word("do")].contains(current.token) {
                try loopStatement(labels: labels)
            } else {
                beginControl(loop: false, labels: labels, labelOnly: true)
                try nestedStatement(annexBFunction: labelledFunction)
                try finishControl(continueAt: program.code.count)
            }
            return
        }
        switch current.token {
        case .symbol(";"): try advance(); return
        case .symbol("{"): try block(); return
        case .word("async") where try startsAsyncFunction():
            let start = current.start
            try advance(); try advance()
            let fn = try function(named: true, asynchronous: true, start: start)
            try declareFunction(fn)
            return
        case .word("function"):
            try advance()
            let fn = try function(named: true)
            try declareFunction(fn)
            return
        case .word("class"):
            let start = current.start
            try advance()
            try classDefinition(start: start, declaration: true)
            return
        case .word("let") where try !startsLexicalDeclaration():
            try sequence(); emit(.complete)
        case .word("let"), .word("const"), .word("var"): try declaration()
        case .word("debugger"): try advance()
        case .word("throw"):
            try advance()
            guard !current.newlineBefore else { throw syntax("Cannot have a newline after 'throw'.", at: previousStart) }
            try sequence()
            emit(.raise)
        case .word("return"):
            guard functionDepth > 0 && !staticBlock else { throw Problem.js("SyntaxError") }
            try advance()
            if current.newlineBefore || [.end, .symbol(";"), .symbol("}")].contains(current.token) { emit(.push(.undefined)) }
            else {
                try sequence()
                if asyncBody && generatorBody { emit(.awaitValue) }
            }
            emit(.finishReturn)
        case .word("if"):
            try advance()
            emit(.clearCompletion)
            try condition()
            let miss = emit(.jumpIfFalse(0))
            try nestedStatement(annexBFunction: true)
            let end = emit(.jump(0))
            program.code[miss] = .jumpIfFalse(program.code.count)
            if current.token == .word("else") { try advance(); try nestedStatement(annexBFunction: true) }
            program.code[end] = .jump(program.code.count)
            return
        case .word("for"), .word("while"), .word("do"): try loopStatement(); return
        case .word("export"):
            guard moduleGoal, blocks.isEmpty && statementDepth == 1 && functionDepth == 0 else { throw Problem.js("SyntaxError") }
            try exportDeclaration(); return
        case .word("import"):
            var look = lexer
            let token = try look.next().token
            if token == .symbol("(") || token == .symbol(".") { try sequence(); emit(.complete); break }
            guard moduleGoal, blocks.isEmpty && statementDepth == 1 && functionDepth == 0 else {
                try sequence(); emit(.complete); break
            }
            try importDeclaration(); return
        case .word("with"):
            guard !program.strict else { throw syntax("'with' statements are not valid in strict mode.") }
            try advance(); try condition()
            emit(.clearCompletion); emit(.enterWith)
            blocks.append(Block(branchCount:program.branchSites.count))
            try nestedStatement()
            _ = try finishBlock(); emit(.leave)
            return
        case .word("switch"): try switchStatement(); return
        case .word("try"):
            try tryStatement()
            return
        case .word("break"), .word("continue"):
            let isBreak = current.token == .word("break")
            try advance()
            var label: Units?
            let statement = isBreak ? "break" : "continue"
            if !current.newlineBefore, case .word(let target) = current.token {
                try consumeLabel(target, in:statement)
                label = Units(target.utf16)
            }
            guard let index = controls.lastIndex(where: { control in
                if let label { return control.labels.contains(label) && (isBreak || control.loop) }
                return !control.labelOnly && (isBreak || control.loop)
            }) else {
                if staticBlock { throw syntax("'" + statement + "' cannot cross static block boundary.") }
                if let label {
                    let name = String(decoding:label,as:UTF16.self)
                    if controls.contains(where: { $0.labels.contains(label) }) { throw syntax("Cannot continue to the label '" + name + "' as it is not targeting a loop.") }
                    throw syntax("Cannot use the undeclared label '" + name + "'.")
                }
                throw syntax("'" + statement + "' is only valid inside a " + (isBreak ? "switch or loop statement." : "loop statement."))
            }
            let at = emit(.branch(0, scopes: blocks.count - controls[index].scopes, handlers: controls[index].handlers))
            let destination = controls[index].scopes
            program.branchSites.append((at,destination))
            if let block = blocks.indices.last, destination < blocks[block].shallowestBranch {
                blocks[block].shallowestBranch = destination
            }
            if isBreak { controls[index].breaks.append(at) } else { controls[index].continues.append(at) }
        default: try sequence(); emit(.complete)
        }
        try terminator()
    }

    private mutating func tryStatement() throws {
        try advance()
        emit(.clearCompletion)
        let cleanup = emit(.saveFinally(nil)), handler = emit(.saveHandler(nil))
        handlers += 2
        try block()
        handlers -= 1
        emit(.removeHandler)
        let done = emit(.jump(0))
        let hasCatch = current.token == .word("catch")
        if hasCatch {
            try advance()
            var binding: BindingPattern?
            if try accept("(") {
                binding = try pattern(defaultAllowed:false,bindingKind:"catch parameter name",listParameter:true)
                guard try accept(")") else { throw syntax(unexpectedToken + ". Expected ')' to end a 'catch' target.") }
            } else if current.token != .symbol("{") {
                throw syntax(unexpectedToken + ". Expected '(' to start a 'catch' target.")
            }
            program.code[handler] = .saveHandler(program.code.count)
            let scope = openScope()
            if let binding { for name in binding.names { try declare(name, .mutable) } }
            if case .name(let name) = binding {
                let key = Units(name.utf16)
                blocks[blocks.count-1].catchName = key
                emit(.simpleCatch(key))
            }
            if let binding { emitBinding(binding, initialize: true) } else { emit(.discard) }
            try block(excluding: Set((binding?.names ?? []).map { Units($0.utf16) }))
            try closeScope(scope)
        }
        program.code[done] = .jump(program.code.count)
        emit(.runFinally)
        if current.token == .word("finally") {
            let end = emit(.jump(0))
            program.code[cleanup] = .saveFinally(program.code.count)
            try advance()
            try block()
            emit(.resumeFinally)
            program.code[end] = .jump(program.code.count)
        } else if !hasCatch { throw Problem.js("SyntaxError") }
        handlers -= 1
    }

    private mutating func beginControl(loop: Bool, labels: Set<Units> = [], labelOnly: Bool = false) {
        controls.append(Control(scopes: blocks.count, handlers: handlers, loop: loop, labels: labels, labelOnly: labelOnly))
    }

    private mutating func finishControl(continueAt: Int) throws {
        guard let entries = controls.popLast() else { throw InterpreterFault.invalidProgram }
        for (sites, target) in [(entries.breaks, program.code.count), (entries.continues, continueAt)] {
            for index in sites {
                guard case .branch(_, let scopes, let handlers) = program.code[index] else { throw InterpreterFault.invalidProgram }
                program.code[index] = .branch(target, scopes: scopes, handlers: handlers)
            }
        }
    }

    private mutating func loopStatement(labels: Set<Units> = []) throws {
        let kind = current.token
        try advance()
        emit(.clearCompletion)
        if kind == .word("do") {
            let start = program.code.count
            beginControl(loop: true, labels: labels)
            try nestedStatement()
            guard current.token == .word("while") else { throw Problem.js("SyntaxError") }
            try advance()
            let test = program.code.count
            try condition()
            emit(.jumpIfFalse(program.code.count + 2))
            emit(.jump(start))
            try finishControl(continueAt: test)
            _ = try accept(";")
            return
        }
        let asynchronous = kind == .word("for") && current.token == .word("await")
        if asynchronous {
            guard asyncBody else { throw Problem.js("SyntaxError") }
            try advance()
        }
        try expect("(")
        let scope = openScope()
        var cleanup: Int?, asyncResource = false
        if kind == .word("for") {
            if try collectionLoop(scope: scope, asynchronous: asynchronous, labels: labels) { return }
            let previous = allowIn
            allowIn = false
            if explicitResources, let async = try startsResourceDeclaration() {
                guard !async || asyncBody else { throw Problem.js("SyntaxError") }
                cleanup = emit(.saveFinally(nil)); handlers += 1
                asyncResource = async
                if async { try advance() }
                try declaration(resource:async)
            } else if [.word("var"), .word("let"), .word("const")].contains(current.token) { try declaration(inForHead: true) }
            else if current.token != .symbol(";") { try sequence(); emit(.discard) }
            allowIn = previous
            if [.word("of"), .word("in")].contains(current.token) {
                throw syntax(unexpectedToken + ". Expected a reference on the left hand side of an enumeration statement.")
            }
            if asynchronous {
                let reason = current.token == .symbol(";") ? ". Unexpected a ';' in for-await-of header." : ". Expected 'of' in for-await syntax."
                throw syntax(unexpectedToken + reason)
            }
            try expect(";")
            if blocks.last?.lexical.values.contains(.mutable) == true { emit(.nextIteration) }
        }
        let test = program.code.count
        if kind == .word("for") && current.token == .symbol(";") { emit(.push(.bool(true))) }
        else { try sequence() }
        let end = emit(.jumpIfFalse(0))
        let body = emit(.jump(0))
        let update = program.code.count
        if kind == .word("for") {
            try expect(";")
            if !blocks[blocks.count - 1].lexical.isEmpty { emit(.nextIteration) }
            if current.token != .symbol(")") { try sequence(); emit(.discard) }
        }
        emit(.jump(test))
        try expect(")")
        program.code[body] = .jump(program.code.count)
        beginControl(loop: true, labels: labels)
        try nestedStatement()
        emit(.jump(update))
        program.code[end] = .jumpIfFalse(program.code.count)
        try finishControl(continueAt: update)
        if let loop = ArrayFillLoop.recognize(program.code, test: test, branch: body, update: update, end: program.code.count) {
            program.code[body] = .fillLoop(loop)
        }
        if let cleanup { finishResources(cleanup,asynchronous:asyncResource) }
        try closeScope(scope,allowElision:true)
    }

    private mutating func collectionLoop(scope: Int, asynchronous: Bool, labels: Set<Units>) throws -> Bool {
        var look = self
        var resource = explicitResources ? try startsResourceDeclaration() : nil
        if resource == false {
            var preview = lexer
            if try preview.next().token == .word("of") {
                // "using of =" introduces a binding in a three-clause loop.
                // "using of iterable" assigns the next value to the name using.
                if try preview.next().token == .symbol("=") { return false }
                resource = nil
            }
        }
        if resource == true {
            guard asyncBody else { throw Problem.js("SyntaxError") }
            try look.advance()
        }
        let binding: BindingKind?
        switch current.token {
        case .word("const"): binding = .constant
        case .word("let"): binding = .mutable
        case .word("var"): binding = .variable
        default: binding = resource == nil ? nil : .constant
        }
        if binding != nil { try look.advance() }
        let targetStart = look.current.start
        let target: BindingPattern
        let startsPattern = look.current.token == .symbol("{") || look.current.token == .symbol("[")
        if try startsPattern && look.followsPattern(["in", "of"]) {
            guard resource == nil else { throw Problem.js("SyntaxError") }
            target = try look.pattern(defaultAllowed: false, assignment: binding == nil)
        } else if binding == nil {
            guard let reference = try? look.assignmentTarget(allowCall:true) else {
                if look.current.token == .word("in") || look.current.token == .word("of") {
                    switch current.token {
                    case .word("void"), .word("delete"), .word("typeof"),
                         .symbol("!"), .symbol("~"), .symbol("+"), .symbol("-"), .symbol("++"), .symbol("--"):
                        return false
                    default: throw syntax("Left side of assignment is not a reference.",at:targetStart)
                    }
                }
                return false
            }
            target = reference
        } else {
            guard case .word(let name) = look.current.token, !Self.reserved.contains(name) else { return false }
            if try look.invalidBinding(name) { throw Problem.js("SyntaxError") }
            target = .name(name)
            try look.advance()
            if binding == .variable && !program.strict && !asynchronous && look.current.token == .symbol("=") {
                try look.advance()
                look.allowIn = false
                look.emit(.name(name))
                let start = look.program.code.count
                try look.value()
                look.inferName(name, from: start)
                look.emit(.assign); look.emit(.discard)
                look.allowIn = allowIn
                guard look.current.token == .word("in") else { return false }
            }
        }
        let op = look.current.token
        if asynchronous && op == .word("in") {
            throw syntax(look.unexpectedToken + ". Expected 'of' in for-await syntax.",at:look.current.start)
        }
        guard (!asynchronous && op == .word("in")) || op == .word("of") else { return false }
        if resource != nil && op == .word("in") { throw Problem.js("SyntaxError") }
        if op == .word("of") && look.current.end - look.current.start != 2 { throw Problem.js("SyntaxError") }
        if let binding, binding != .variable, target.names.contains("let") { throw Problem.js("SyntaxError") }
        if binding == nil && op == .word("of"), current.token == .word("async"),
           current.end - current.start == 5, case .name("async") = target {
            if asynchronous { throw syntax(look.unexpectedToken, at:look.current.start) }
            try look.advance()
            if look.current.token == .symbol("=>") { return false }
            throw Problem.js("SyntaxError")
        }
        self = look
        try advance()
        if let binding { for name in target.names { try declare(name, binding) } }
        if op == .word("in") { try sequence() } else { try value() }
        let source = lexer.source(targetStart, previousEnd)
        try expect(")")
        program.sourceAt[program.code.count] = source
        emit(asynchronous ? .iterateAsync : .iterate(keys: op == .word("in")))
        let close = asynchronous ? emit(.saveFinally(nil)) : nil
        handlers += 1
        let again = program.code.count
        if asynchronous { emit(.asyncNext); emit(.awaitValue) }
        let end = emit(asynchronous ? .asyncStep(0) : .advanceIterator(0))
        if let binding, binding != .variable, !target.names.isEmpty { emit(.freshIteration) }
        beginControl(loop: true, labels: labels)
        var cleanup: Int?
        if let resource {
            cleanup = emit(.saveIterationResource(nil)); handlers += 1
            emit(.addResource(asynchronous:resource))
        }
        emitBinding(target, initialize: binding != nil)
        try nestedStatement()
        if let cleanup { finishResources(cleanup,asynchronous:resource == true,iteration:true) }
        emit(.jump(again))
        program.code[end] = asynchronous ? .asyncStep(program.code.count) : .advanceIterator(program.code.count)
        try finishControl(continueAt: again)
        handlers -= 1
        if let close {
            emit(.runFinally)
            let done = emit(.jump(0))
            program.code[close] = .saveFinally(program.code.count)
            let handler = emit(.saveHandler(nil))
            let skip = emit(.asyncClose(0))
            emit(.awaitValue); emit(.requireIteratorObject)
            program.code[skip] = .asyncClose(program.code.count)
            emit(.removeHandler)
            let resume = emit(.jump(0))
            program.code[handler] = .saveHandler(program.code.count)
            emit(.closeError)
            program.code[resume] = .jump(program.code.count)
            emit(.resumeFinally)
            program.code[done] = .jump(program.code.count)
            emit(.discard)
        } else { emit(.closeIteration) }
        try closeScope(scope,allowElision:true)
        return true
    }

    private mutating func switchStatement() throws {
        try advance()
        emit(.clearCompletion)
        try condition()
        try expect("{")
        let scope = openScope()
        beginControl(loop: false)
        var fallThrough: Int?
        var fallback: Int?
        var checks: [(start:Int, body:Int)] = []
        while current.token != .symbol("}") {
            let isDefault = current.token == .word("default")
            guard isDefault || current.token == .word("case") else { throw Problem.js("SyntaxError") }
            try advance()
            let start = program.code.count
            let next: Int
            if isDefault {
                guard fallback == nil else { throw Problem.js("SyntaxError") }
                next = emit(.jump(0))
            } else {
                emit(.duplicate)
                try sequence()
                emit(.binary("==="))
                next = emit(.jumpIfFalse(0))
                emit(.discard)
            }
            try expect(":")
            let body = program.code.count
            if isDefault { fallback = body } else { checks.append((start,body)) }
            if let previous = fallThrough { program.code[previous] = .jump(body) }
            while ![.word("case"), .word("default"), .symbol("}"), .end].contains(current.token) { try statement() }
            fallThrough = emit(.jump(0))
            if isDefault { program.code[next] = .jump(program.code.count) }
            else { program.code[next] = .jumpIfFalse(program.code.count) }
        }
        try expect("}")
        emit(.discard)
        if let fallback { emit(.jump(fallback)) }
        if let fallThrough { program.code[fallThrough] = .jump(program.code.count) }
        if let first = checks.first, let table = SwitchTable(code:program.code,checks:checks,missing:fallback ?? program.code.count,fallback:fallback) {
            program.code[first.start] = .dispatchSwitch(table)
        }
        try finishControl(continueAt: 0)
        try closeScope(scope,allowElision:true)
    }

    private func invalidBinding(_ name: String) throws -> Bool {
        if name == "enum" || name == "await" && (asyncBody || staticBlock) || name == "yield" && generatorBody { return true }
        return program.strict && ["arguments", "eval", "let", "yield", "static", "implements", "interface", "package", "private", "protected", "public"].contains(name)
    }

    private func invalidReference(_ name: String) throws -> Bool {
        if Self.reserved.contains(name) { return true }
        if name == "arguments" { return initializer }
        if name == "eval" { return false }
        return try invalidBinding(name)
    }

    private mutating func consumeLabel(_ name: String, in statement: String? = nil) throws {
        let suffix = statement.map { ". Expected an identifier as the target for a " + $0 + " statement." } ?? ""
        if Self.reserved.contains(name) || name == "yield" && (generatorBody || program.strict) { throw syntax("Unexpected keyword '" + name + "'" + suffix) }
        if name == "enum" { throw syntax("Unexpected use of reserved word 'enum'" + suffix) }
        if program.strict && ["let","static","implements","interface","package","private","protected","public"].contains(name) {
            throw syntax("Unexpected use of reserved word '" + name + "' in strict mode" + suffix)
        }
        try advance()
    }

    private var awaitContext: String {
        moduleGoal && functionDepth == 0 ? "in a module." : "in an async function."
    }

    private mutating func checkContextualBinding(_ name: String, kind: String?, at offset: Int? = nil) throws {
        guard let kind else { return }
        if program.strict && (name == "arguments" || name == "eval") && (kind == "variable name" || kind == "lexical variable name") {
            throw syntax("Cannot declare a variable named '" + name + "' in strict mode.",at:offset)
        }
        if name == "yield", program.strict || generatorBody {
            if kind == "import" { throw syntax("Cannot use keyword as imported binding name.", at:offset) }
            let context = program.strict ? "strict mode." : "a generator function."
            throw syntax("Cannot use 'yield' as a " + kind + " in " + context, at:offset)
        }
        guard name == "await", asyncBody else { return }
        if kind == "import" { throw syntax("Cannot use 'await' as an imported binding name.", at:offset) }
        if kind == "parameter default" { throw syntax("Cannot use 'await' within a parameter default expression.", at:offset) }
        throw syntax("Cannot use 'await' as a " + kind + " " + awaitContext, at:offset)
    }

    private mutating func identifier(bindingKind: String? = nil) throws -> String {
        if case .escapedKeyword = current.token {
            let spelling = String(decoding:lexer.source(current.start,current.end),as:UTF16.self)
            throw syntax("Unexpected escaped characters in keyword token: '" + spelling + "'")
        }
        guard case .word(let name) = current.token, !Self.reserved.contains(name) else { throw Problem.js("SyntaxError") }
        try checkContextualBinding(name, kind:bindingKind)
        if try invalidBinding(name) { throw Problem.js("SyntaxError") }
        try advance()
        return name
    }

    private mutating func capturedValue(named name: String? = nil) throws -> Program {
        let outer = program
        program = Program(source: outer.source, strict: outer.strict, origin: outer.origin)
        defer { program = outer }
        try value()
        if let name { inferName(name, from: 0) }
        emit(.complete)
        return program
    }

    private mutating func assignmentTarget(allowCall: Bool = false) throws -> BindingPattern {
        let outer = program
        program = Program(source: outer.source, strict: outer.strict, origin: outer.origin)
        defer { program = outer }
        let reference = try expression(14, depth: 0)
        if !allowCall && !reference { throw Problem.js("SyntaxError") }
        try requireAssignmentTarget(reference)
        if program.code.count == 1, case .name(let n) = program.code[0] {
            if outer.strict && (n == "arguments" || n == "eval") { throw Problem.js("SyntaxError") }
            return .name(n)
        }
        // A subsequent ordinary access may use a parenthesized chain as its base.
        for case .optionalBase(let end) in program.code where end == program.code.count { throw Problem.js("SyntaxError") }
        return .reference(program)
    }

    // Speculative delimiter scans must consume regex bodies as a single token.
    private func scanDelimiter(_ item: Lexeme, _ look: inout Lexer, _ expressionStart: inout Bool) throws -> Token {
        if expressionStart && (item.token == .symbol("/") || item.token == .symbol("/=")) {
            _ = try look.regularExpression(item.start)
            expressionStart = false
            return .string([])
        }
        switch item.token {
        case .symbol(let op): expressionStart = ![")","]","}","++","--","."].contains(op)
        case .word(let word): expressionStart = ["return","throw","void","delete","typeof","new","in","instanceof","yield","await"].contains(word)
        default: expressionStart = false
        }
        return item.token
    }

    private func followsPattern(_ tokens: Set<String>) throws -> Bool {
        var look = lexer, current = self.current.token, expressionStart = true
        var depth = 0
        while current != .end {
            switch current {
            case .symbol("{"), .symbol("["), .symbol("("): depth += 1
            case .symbol("}"), .symbol("]"), .symbol(")"): depth -= 1
            default: break
            }
            guard let scanned = try? look.next() else { return false }; current = try scanDelimiter(scanned,&look,&expressionStart)
            if depth == 0 {
                switch current {
                case .symbol(let s), .word(let s): return tokens.contains(s)
                case .template: return tokens.contains("`")
                default: return false
                }
            }
        }
        return false
    }

    private mutating func pattern(_ depth: Int = 0, defaultAllowed: Bool = true, assignment: Bool = false, bindingKind: String? = nil, listParameter: Bool = false, declaring: BindingKind? = nil) throws -> BindingPattern {
        try checkDepth(depth + functionDepth + statementDepth + expressionDepth)
        let start = current.start
        func declareName(_ name: String, token: String, offset: Int) throws {
            guard let declaring else { return }
            if declaring != .variable && name == "let" { throw syntax("Cannot use 'let' as a lexical variable name.",at:offset) }
            do { try declare(name,declaring) }
            catch Problem.js("SyntaxError", nil) {
                if declaring != .variable {
                    throw syntax(token + ". Cannot declare a lexical variable twice: '" + name + "'.",at:offset)
                }
                throw Problem.js("SyntaxError")
            }
        }
        func namedTarget() throws -> BindingPattern {
            if assignment { return try assignmentTarget() }
            let token = unexpectedToken, offset = current.start
            let name = try identifier(bindingKind:bindingKind)
            try declareName(name,token:token,offset:offset)
            return .name(name)
        }
        var binding: BindingPattern
        // An object or array literal can be the base of a property reference inside a pattern.
        let startsLiteral = current.token == .symbol("{") || current.token == .symbol("[")
        if try assignment && startsLiteral && followsPattern([".", "[", "(", "?.", "`"]) {
            binding = try assignmentTarget()
        } else if try accept("[") {
            var items: [BindingPattern?] = [], rest: BindingPattern?
            while current.token != .symbol("]") {
                if try accept(",") { items.append(nil); continue }
                if try accept("...") {
                    rest = try pattern(depth + 1, defaultAllowed: false, assignment:assignment,bindingKind:bindingKind,declaring:declaring)
                    guard current.token == .symbol("]") else { throw syntax(unexpectedToken + ". Expected a closing ']' following a rest element destructuring pattern.") }
                    break
                }
                items.append(try pattern(depth + 1, assignment:assignment,bindingKind:bindingKind,declaring:declaring))
                if !(try accept(",")) { break }
            }
            try expect("]")
            binding = .array(items, rest: rest, source: lexer.source(start, previousEnd))
        } else if try accept("{") {
            var properties: [(BindingKey, BindingPattern)] = [], rest: BindingPattern?
            while current.token != .symbol("}") {
                if try accept("...") { rest = try namedTarget(); break }
                let key: BindingKey
                var shorthand: String?
                if try accept("[") { key = .computed(try capturedValue()); try expect("]") }
                else {
                    switch current.token {
                    case .word(let name): key = .literal(Units(name.utf16)); shorthand = name
                    case .symbol("@") where shellBuiltinRealm != nil:
                        try advance()
                        guard case .word(let name) = current.token else { throw Problem.js("SyntaxError") }
                        key = .builtinPrivate(Units(name.utf16))
                        shorthand = "\0" + name
                    case .escapedKeyword(let name): key = .literal(Units(name.utf16)); shorthand = name
                    case .number(let n): key = .literal(Units(numberText(n).utf16))
                    case .bigint(let n): key = .literal(Units(n.string().utf16))
                    case .string(let name): key = .literal(name)
                    default: throw syntax(unexpectedToken + ". Expected a property name.")
                    }
                    try advance()
                }
                var target: BindingPattern
                if try accept(":") { target = try pattern(depth + 1, assignment:assignment,bindingKind:bindingKind,declaring:declaring) }
                else if let name = shorthand, !Self.reserved.contains(name) {
                    if name == "yield", program.strict || generatorBody {
                        throw syntax("Cannot use abbreviated destructuring syntax for keyword 'yield'.", at:previousStart)
                    }
                    try checkContextualBinding(name, kind:bindingKind, at:previousStart)
                    if try invalidBinding(name) { throw Problem.js("SyntaxError") }
                    try declareName(name,token:unexpectedToken,offset:current.start)
                    target = .name(name)
                    if try accept("=") {
                        let equals = previousStart
                        do { target = .fallback(target, try capturedValue(named:name)) }
                        catch Problem.js("SyntaxError", _) where assignment {
                            throw syntax("Unexpected token '='. Expected a ':' following the property name '" + name + "'.",at:equals)
                        }
                    }
                } else if let name = shorthand {
                    throw syntax("Cannot use abbreviated destructuring syntax for keyword '" + name + "'.", at:previousStart)
                } else { throw syntax(unexpectedToken + ". Expected a ':' prior to a named destructuring property.") }
                properties.append((key, target))
                if !(try accept(",")) { break }
            }
            try expect("}")
            binding = .object(properties, rest: rest)
        } else {
            if listParameter {
                switch current.token {
                case .word, .escapedKeyword, .invalid, .end: break
                default: throw syntax(unexpectedToken + ". Expected a parameter pattern or a ')' in parameter list.")
                }
            }
            binding = try namedTarget()
        }
        if defaultAllowed && current.token == .symbol("=") {
            try advance()
            let name: String? = if case .name(let n) = binding { n } else { nil }
            binding = .fallback(binding, try capturedValue(named: name))
        }
        return binding
    }

    private mutating func parameters(until end: Token, generator: Bool = false, asynchronous: Bool = false,
                                     method: Bool = false, derived: Bool = false, arrow: Bool = false) throws -> Parameters {
        let context = (generatorBody, asyncBody, parsingFormals, allowsSuper, allowsSuperCall, newTargetAllowed, initializer, staticBlock)
        let bindingKind = arrow && parsingFormals && asyncBody ? "parameter default" : "parameter name"
        defer { (generatorBody, asyncBody, parsingFormals, allowsSuper, allowsSuperCall, newTargetAllowed, initializer, staticBlock) = context }
        let outerArrowFormals = parsingArrowFormals
        parsingArrowFormals = arrow
        defer { parsingArrowFormals = outerArrowFormals }
        parsingFormals = true
        generatorBody = generator || arrow && generatorBody
        asyncBody = asynchronous || arrow && asyncBody
        if !arrow { allowsSuper = method; allowsSuperCall = derived; newTargetAllowed = true; initializer = false; staticBlock = false }

        var params = Parameters()
        if current.token != end {
            repeat {
                let restStart = current.start
                if try accept("...") {
                    params.rest = try pattern(defaultAllowed:false,bindingKind:bindingKind,listParameter:!arrow)
                    if current.token == .symbol(",") {
                        if arrow { throw syntax("Unexpected token '...'",at:restStart) }
                        throw syntax(unexpectedToken + ". Rest parameter should be the last parameter in a function declaration.")
                    }
                    break
                }
                params.items.append(try pattern(bindingKind:bindingKind,listParameter:!arrow))
            } while try accept(",") && current.token != end
        }
        guard current.token == end else { throw Problem.js("SyntaxError") }
        if !params.simple {
            let outer = program
            program = Program(source: outer.source, strict: outer.strict, origin: outer.origin)
            for (i, item) in params.items.enumerated() {
                emit(.parameter(i, rest: false))
                emitBinding(item, initialize: true)
            }
            if let rest = params.rest {
                emit(.parameter(params.items.count, rest: true))
                emitBinding(rest, initialize: true)
            }
            params.prologue = program
            program = outer
        }
        return params
    }

    mutating func dynamicParameters(generator: Bool, asynchronous: Bool) throws -> Parameters {
        try parameters(until: .end, generator: generator, asynchronous: asynchronous)
    }

    mutating func dynamicFunction(_ params: Parameters, source: Units, generator: Bool = false, asynchronous: Bool = false) throws -> FunctionCode {
        functionDepth = 1
        asyncBody = asynchronous
        generatorBody = generator
        newTargetAllowed = true
        try statements(untilBrace: false, directives: true)
        try validateParameters(params, name: "anonymous", unique: false)
        program.finishFunction(params, synchronous: !asynchronous && !generator, generator: generator && !asynchronous)
        return FunctionCode(name: "anonymous", source: source[...], parameters: params, executable: ExecutableProgram(program), arrow: false, generator: generator, asynchronous: asynchronous, constructible: !generator && !asynchronous)
    }

    private mutating func validateParameters(_ signature: Parameters, name: String, unique: Bool) throws {
        let params = signature.names
        if program.strict && !unique && name == "yield" { throw Problem.js("SyntaxError") }
        if program.strictDirective && !signature.simple { throw syntax("'use strict' directive not allowed inside a function with a non-simple parameter list.") }
        if asyncBody && params.contains("await") { throw syntax("Cannot use 'await' as a parameter name in an async function.") }
        if generatorBody && params.contains("yield") { throw syntax("Cannot use 'yield' as a parameter name in a generator function.") }
        if program.strict || unique || !signature.simple {
            var seen = Set<Units>()
            for p in params where !seen.insert(Units(p.utf16)).inserted {
                if program.strict { throw syntax("Invalid parameters or function name in strict mode.") }
                let context = unique ? "an arrow function" : "function with default parameter values"
                throw syntax("Duplicate parameter '" + p + "' not allowed in " + context + ".")
            }
        }
        if program.strict && (name == "arguments" || name == "eval") { throw syntax("'" + name + "' is not a valid function name in strict mode.") }
        if program.strict && params.contains(where: { $0 == "arguments" || $0 == "eval" }) { throw syntax("Invalid parameters or function name in strict mode.") }
        for p in params where program.bindings[p] == .mutable || program.bindings[p] == .constant {
            let kind = program.bindings[p] == .mutable ? "let" : "const"
            throw syntax("Cannot declare a " + kind + " variable twice: '" + p + "'.")
        }
    }

    private func startsAsyncFunction() throws -> Bool {
        var look = lexer
        let next = try look.next()
        return current.end - current.start == 5 && next.token == .word("function") && !next.newlineBefore
    }

    private mutating func function(named: Bool, asynchronous: Bool = false, start explicitStart: Int? = nil) throws -> FunctionCode {
        let start = explicitStart ?? previousStart
        let generator = try accept("*")
        var name = ""
        if named || current.token != .symbol("(") {
            if named && current.token == .symbol("(") { throw syntax("Function statements must have a name.") }
            if current.token == .word("await"), asyncBody, named || asynchronous {
                throw syntax("Cannot declare function named 'await' " + awaitContext)
            }
            if current.token == .word("yield") {
                if program.strict {
                    let kind = generator ? "generator function" : "function"
                    throw syntax("Cannot use 'yield' as a " + kind + " name in strict mode.")
                }
                if generator && !named { throw syntax("Cannot declare generator function named 'yield'.") }
                if generatorBody && named {
                    throw syntax(generator ? "Cannot use 'yield' as a generator function name in a generator function." : "Unexpected keyword 'yield'")
                }
            }
            if !named && current.token == .word("await") && !asynchronous {
                name = "await"
                try advance()
            } else if !named && !generator && !program.strict && current.token == .word("yield") {
                name = "yield"
                try advance()
            } else { name = try identifier() }
            if !named && (generator && name == "yield" || asynchronous && name == "await") { throw Problem.js("SyntaxError") }
        }
        try expect("(")
        let params = try parameters(until: .symbol(")"), generator: generator, asynchronous: asynchronous)
        try expect(")")
        let fn = try functionBody(name, params, start: start, arrow: false, generator: generator, asynchronous: asynchronous)
        if !named && !name.isEmpty { return fn.updating { $0.bindsName = true } }
        return fn
    }

    private mutating func functionBody(_ name: String, _ params: Parameters, start: Int, arrow: Bool, method: Bool = false,
                                       generator: Bool = false, asynchronous: Bool = false, derivedConstructor: Bool = false, field: Bool = false, literalFieldName: Units? = nil, blockInitializer: Bool = false) throws -> FunctionCode {
        let formals = parsingFormals, inAllowed = allowIn
        parsingFormals = false; allowIn = true
        defer { parsingFormals = formals; allowIn = inAllowed }
        let outerAsync = asyncBody
        asyncBody = asynchronous
        defer { asyncBody = outerAsync }
        let outerGenerator = generatorBody
        generatorBody = generator
        defer { generatorBody = outerGenerator }
        let context = (allowsSuper, allowsSuperCall, newTargetAllowed, initializer, staticBlock)
        defer { (allowsSuper, allowsSuperCall, newTargetAllowed, initializer, staticBlock) = context }
        if !arrow {
            allowsSuper = method
            allowsSuperCall = derivedConstructor
            newTargetAllowed = true
            initializer = field || blockInitializer
        }
        staticBlock = blockInitializer
        let parent = program, outerBlocks = blocks, outerControls = controls, outerHandlers = handlers
        program = Program(source: parent.source, strict: parent.strict, origin: parent.origin)
        blocks = []; controls = []; handlers = 0
        functionDepth += 1
        defer { program = parent; blocks = outerBlocks; controls = outerControls; handlers = outerHandlers; functionDepth -= 1 }
        try checkDepth(functionDepth + statementDepth + expressionDepth)
        if field {
            if literalFieldName == nil { emit(.fieldName) }
            let start = program.code.count
            try value()
            inferName(units:literalFieldName, from:start)
            emit(.finishReturn)
        } else if try accept("{") {
            try statements(untilBrace: true, directives: !blockInitializer)
            try expect("}")
        } else if arrow {
            allowIn = inAllowed
            try value()
            emit(.finishReturn)
        } else { throw Problem.js("SyntaxError") }
        try validateParameters(params, name: method ? "" : name, unique: arrow || method)
        program.finishFunction(params, synchronous: !asynchronous && !generator, generator: generator && !asynchronous,
                               ownArguments: !arrow && !field && !blockInitializer)
        return FunctionCode(name: name, source: lexer.source(start, previousEnd), parameters: params, executable: ExecutableProgram(program),
                            arrow: arrow, generator: generator, asynchronous: asynchronous, fieldInitializer: field,
                            constructible: !arrow && !method && !generator && !asynchronous)
    }

    private mutating func declareFunction(_ fn: FunctionCode) throws {
        if blocks.isEmpty {
            try declare(fn.name, moduleGoal && functionDepth == 0 ? .mutable : .variable, as:fn.asynchronous ? "async function" : "function")
            program.declarations.append(fn)
        } else {
            let i = blocks.count - 1, key = Units(fn.name.utf16)
            let legacy = !program.strict && !fn.generator && !fn.asynchronous
            let duplicate = legacy && blocks[i].functions.contains { Units($0.name.utf16) == key && !$0.generator && !$0.asynchronous }
            if !duplicate { try declare(fn.name, .mutable, as:"function") }
            blocks[i].functions.append(fn)
            if legacy {
                let pc = emit(.annexCopy(key))
                blocks[i].ownCopies[pc] = key
            }
        }
    }

    private mutating func declare(_ name: String, _ kind: BindingKind, as category: String? = nil) throws {
        func duplicate() -> String {
            switch category {
            case "import": return "Cannot declare an imported binding name twice: '\(name)'."
            case "class": return "Cannot declare a class twice: '\(name)'."
            case "async function": return "Cannot declare an async function that shadows a let/const/class/function variable '\(name)'."
            case "function": return "Cannot declare a function that shadows a let/const/class/function variable '\(name)'."
            default:
                if kind == .variable { return "Cannot declare a var variable that shadows a let/const/class variable: '\(name)'." }
                return "Cannot declare a " + (kind == .constant ? "const" : "let") + " variable twice: '\(name)'."
            }
        }
        if kind == .variable {
            for i in blocks.indices {
                guard blocks[i].lexical[name] == nil || blocks[i].catchName == Units(name.utf16) else { throw syntax(duplicate()) }
                blocks[i].varNames.insert(Units(name.utf16))
            }
        } else if !blocks.isEmpty {
            let i = blocks.count - 1
            guard blocks[i].lexical[name] == nil && !blocks[i].varNames.contains(Units(name.utf16)) && !blocks[i].forbiddenLexical.contains(Units(name.utf16)) else { throw syntax(duplicate()) }
            blocks[i].lexical[name] = kind
            return
        }
        if let existing = program.bindings[name], kind != .variable || existing != .variable { throw syntax(duplicate()) }
        program.bindings[name] = kind
        if exportingDeclaration && functionDepth == 0 && blocks.isEmpty && category != "class" {
            try addExport(Units(name.utf16),.local(Units(name.utf16)),declaration:category)
        }
    }

    private mutating func sequence() throws {
        try value()
        while try accept(",") { emit(.discard); try value() }
    }

    private func startsLexicalDeclaration() throws -> Bool {
        if current.end - current.start != 3 { return false }
        if program.strict { return true }
        var look = lexer
        let next = try look.next().token
        if case .word(let word) = next { return !Self.reserved.contains(word) }
        return next == .symbol("[") || next == .symbol("{")
    }

    private mutating func declaration(resource: Bool? = nil, inForHead: Bool = false) throws {
        let kind: BindingKind = current.token == .word("var") ? .variable :
            (current.token == .word("let") ? .mutable : .constant)
        let bindingName = kind == .variable ? "variable name" : "lexical variable name"
        try advance()
        var count = 0
        repeat {
            count += 1
            if current.token == .symbol("{") || current.token == .symbol("[") {
                guard resource == nil else { throw Problem.js("SyntaxError") }
                let target = try pattern(defaultAllowed:false,bindingKind:bindingName,declaring:kind)
                // JSC permits an uninitialized binding pattern in a three-clause for head.
                if inForHead && current.token != .symbol("=") { continue }
                try expect("=")
                try value()
                emitBinding(target, initialize: true)
                continue
            }
            guard case .word(let name) = current.token, !Self.reserved.contains(name) else {
                if case .word(let keyword) = current.token {
                    throw syntax("Cannot use the keyword '" + keyword + "' as a " + bindingName + ".")
                }
                switch current.token {
                case .invalid, .end: throw syntax(unexpectedToken)
                default: throw syntax(unexpectedToken + ". Expected a parameter pattern or a ')' in parameter list.")
                }
            }
            if program.strict && (name == "eval" || name == "arguments") {
                throw syntax("Cannot declare a variable named " + name + " in strict mode.")
            }
            try checkContextualBinding(name, kind:bindingName)
            if try invalidBinding(name) || kind != .variable && name == "let" { throw Problem.js("SyntaxError") }
            try declare(name, kind)
            try advance()
            if try accept("=") {
                if kind == .variable { emit(.name(name)) }
                let start = program.code.count
                try value()
                inferName(name, from: start)
                if let resource { emit(.addResource(asynchronous:resource)) }
                if kind == .variable { emit(.assign); emit(.discard) }
                else { emit(.initialize(name)) }
            } else if kind == .constant {
                throw syntax(unexpectedToken + ". const declared variable '" + name + "' must have an initializer.")
            } else if kind == .mutable {
                emit(.push(.undefined))
                emit(.initialize(name))
            }
        } while try accept(",")
        if inForHead, current.token == .word("in") || current.token == .word("of") {
            if count > 1 { throw syntax(unexpectedToken + ". can only declare a single variable in an enumeration.") }
            let name = current.token == .word("in") ? "for-in" : "for-of"
            throw syntax("Cannot assign to the loop variable inside a " + name + " loop header.")
        }
    }

    // Parsing emits a flat instruction stream. References remain on the operand stack
    // until an operation needs their value (assignment and typeof handle them specially).
    @discardableResult
    private mutating func inferName(_ name: String?, from start: Int) -> Bool {
        inferName(units:name.map { Units($0.utf16) }, from:start)
    }

    @discardableResult
    private mutating func inferName(units name: Units?, from start: Int) -> Bool {
        if program.code.count == start + 1, case .closure(let fn) = program.code[start], fn.name.isEmpty {
            program.code[start] = .closure(fn.updating { $0.inferredName = name; $0.usesComputedName = name == nil })
            return true
        }
        guard start < program.code.count, case .enter = program.code[start], case .leave = program.code.last else { return false }
        var depth = 0, constructor: Int?
        for index in start..<program.code.count {
            switch program.code[index] {
            case .enter: depth += 1
            case .leave:
                depth -= 1
                if depth == 0 && index != program.code.count - 1 { return false }
            case .beginClass where depth == 1: constructor = index
            default: break
            }
        }
        if let i = constructor, case .beginClass(let code, let derived, let names) = program.code[i], code.name.isEmpty {
            let named = code.updating { $0.inferredName = name; $0.usesComputedName = name == nil }
            program.code[i] = .beginClass(named, derived: derived, privateNames: names)
            return true
        }
        return false
    }

    private mutating func value(_ precedence: Int = 1, depth: Int = 0, logical: String? = nil) throws {
        if try expression(precedence, depth: depth, logical: logical) { emit(.read) }
    }

    private static let precedence = [
        "=": 1, "+=": 1, "-=": 1, "*=": 1, "/=": 1, "%=": 1, "**=": 1,
        "&&=": 1, "||=": 1, "??=": 1, "&=": 1, "|=": 1, "^=": 1, "<<=": 1, ">>=": 1, ">>>=": 1,
        "?": 2, "??": 3, "||": 3, "&&": 4, "|": 5, "^": 6, "&": 7,
        "===": 8, "!==": 8, "==": 8, "!=": 8,
        "<": 9, "<=": 9, ">": 9, ">=": 9, "instanceof": 9, "in": 9,
        "<<": 10, ">>": 10, ">>>": 10, "+": 11, "-": 11, "*": 12, "/": 12, "%": 12, "**": 13,
    ]

    private mutating func arguments() throws -> Int {
        try expect("(")
        var fixed = 0, dynamic = false
        if current.token != .symbol(")") {
            repeat {
                let spread = try accept("...")
                if spread && !dynamic {
                    emit(.argumentList(fixed))
                    dynamic = true
                }
                try value(depth:expressionDepth)
                if dynamic { emit(.appendArgument(spread:spread)) } else { fixed += 1 }
            } while try accept(",") && current.token != .symbol(")")
        }
        try expect(")")
        return dynamic ? -1 : fixed
    }

    private var expressionDepth = 0
    private mutating func member(_ op: String, depth: Int) throws {
        try advance()
        if op == "." {
            if case .privateName(let name) = current.token {
                let key = try usePrivate(name)
                try advance()
                emit(.privateProperty(key))
                return
            }
            switch current.token {
            case .word(let key), .escapedKeyword(let key): emit(.push(.string(Units(key.utf16))))
            default: throw Problem.js("SyntaxError")
            }
            try advance()
        } else {
            try sequence()
            try expect("]")
        }
        emit(.property)
    }

    private mutating func templateSubstitution() throws {
        if current.start < current.end, lexer.source(current.start,current.start + 1).first == 125 {
            throw syntax("Unexpected token '}'. Template literal expression cannot be empty.")
        }
        try sequence()
    }

    private mutating func taggedTemplate() throws {
        containsTemplateSite = true
        emit(.prepareCall)
        let slot = emit(.push(.undefined))
        var cooked: [Value] = [], raw: [Value] = []
        while case .template(let content, let resume, let tail) = current.token, resume == !cooked.isEmpty {
            var text: Units = [], cr = false
            for u in lexer.source(current.start + 1, current.end - (tail ? 1 : 2)) {
                if u != 10 || !cr { text.append(u == 13 ? 10 : u) }
                cr = u == 13
            }
            raw.append(.string(text))
            cooked.append(content.map(Value.string) ?? .undefined)
            try advance()
            if tail {
                program.code[slot] = .templateObject(TemplateSite(cooked: cooked, raw: raw))
                emit(.call(cooked.count, construct: false))
                return
            }
            try templateSubstitution()
        }
        throw Problem.js("SyntaxError")
    }

    private mutating func expression(_ minimum: Int, depth: Int, logical: String? = nil) throws -> Bool {
        expressionDepth += 1
        defer { expressionDepth -= 1 }
        try checkDepth(expressionDepth + statementDepth + functionDepth)
        if minimum == 1, current.token == .symbol("[") || current.token == .symbol("{"), try followsPattern(["="]) {
            let target = try pattern(defaultAllowed: false, assignment: true)
            try expect("=")
            try value(depth: depth + 1)
            emit(.duplicate)
            emitBinding(target, initialize: false)
            return false
        }
        if generatorBody && current.token == .word("yield") {
            if parsingFormals {
                let context = parsingArrowFormals ? "out of generator." : "within parameters."
                throw syntax("Unexpected keyword 'yield'. Cannot use yield expression " + context)
            }
            guard minimum == 1 else { throw Problem.js("SyntaxError") }
            try advance()
            let delegated = !current.newlineBefore && current.token == .symbol("*")
            let star = current.start
            if delegated { try advance() }
            let templateEnd: Bool = if case .template(_, resume: true, _) = current.token { true } else { false }
            if !delegated && (templateEnd || current.newlineBefore || [.end, .symbol("}"), .symbol(";"), .symbol(")"), .symbol("]"), .symbol(","), .symbol(":")].contains(current.token)) { emit(.push(.undefined)) }
            else if delegated {
                do { try value(depth: depth + 1) }
                catch Problem.js("SyntaxError", nil) { throw syntax("Unexpected token '*'", at:star) }
            } else { try value(depth: depth + 1) }
            if delegated && asyncBody {
                emit(.startAsyncDelegate)
                let again = emit(.callAsyncDelegate)
                emit(.awaitValue)
                emit(.receiveAsyncDelegate(again))
            } else { emit(delegated ? .yieldDelegate : .yieldValue) }
            return false
        }
        let expressionStart = current.start, firstInstruction = program.code.count
        var reference = try primary(depth, allowArrow: minimum == 1, allowPrivateIn: allowIn && minimum <= 9)
        if program.code.count == firstInstruction + 1, case .closure(let fn) = program.code[firstInstruction],
           fn.arrow && fn.source.startIndex == expressionStart { return false }
        var chain: [Int] = []
        var optionalTarget = false
        var logicalGroup = logical
        while true {
            if case .template(_, resume: false, _) = current.token {
                guard !optionalTarget else { throw Problem.js("SyntaxError") }
                try taggedTemplate(); reference = false
                continue
            }
            if !chain.isEmpty && ![.symbol("?."), .symbol("."), .symbol("["), .symbol("(")].contains(current.token) {
                for index in chain { program.code[index] = .optionalBase(program.code.count) }
                program.optionalTargets.insert(program.code.count)
                chain.removeAll()
            }
            let op: String
            switch current.token {
            case .symbol(let s): op = s
            case .word("instanceof"): op = "instanceof"
            case .word("in") where allowIn: op = "in"
            default: return reference
            }
            if op == "?." {
                try advance()
                optionalTarget = true
                if current.token == .symbol("(") {
                    emit(.prepareCall)
                    chain.append(emit(.optionalBase(0)))
                    let count = try arguments()
                    emit(.call(count, construct: false))
                    reference = false
                } else {
                    chain.append(emit(.optionalBase(0)))
                    if current.token == .symbol("[") { try member("[", depth: depth) }
                    else {
                        if case .privateName(let name) = current.token {
                            let key = try usePrivate(name)
                            try advance()
                            let pc = emit(.privateProperty(key))
                            program.sourceAt[pc] = lexer.source(expressionStart,previousEnd)
                            reference = true
                            continue
                        }
                        switch current.token {
                        case .word(let name), .escapedKeyword(let name): emit(.push(.string(Units(name.utf16))))
                        default: throw Problem.js("SyntaxError")
                        }
                        try advance()
                        emit(.property)
                    }
                    reference = true
                }
                continue
            }
            if op == "(" {
                let calleeEnd = previousEnd
                emit(.prepareCall)
                let count = try arguments()
                emit(.call(count, construct: false), at: calleeEnd)
                program.sourceAt[program.code.count-1] = lexer.source(expressionStart, previousEnd)
                program.calleeAt[program.code.count-1] = lexer.source(expressionStart, calleeEnd)
                if !optionalTarget { program.callTargets.insert(program.code.count) }
                reference = false
                continue
            }
            if op == "." || op == "[" {
                if reference { emit(.read) }
                try member(op, depth: depth)
                program.sourceAt[program.code.count-1] = lexer.source(expressionStart, previousEnd)
                reference = true
                continue
            }
            if op == "++" || op == "--" {
                if current.newlineBefore { return reference }
                guard !optionalTarget else { throw Problem.js("SyntaxError") }
                try requireAssignmentTarget(reference, update: "come before a postfix operator.")
                try checkUpdateTarget()
                try advance()
                emit(.update(op == "++" ? 1 : -1, prefix: false))
                reference = false
                continue
            }
            guard let precedence = Self.precedence[op], precedence >= minimum else { break }
            try advance()
            if precedence == 1 {
                if !reference && ["&&=", "||=", "??="].contains(op) { throw Problem.js("SyntaxError") }
                try requireAssignmentTarget(reference)
                if program.strict, case .name(let name) = program.code.last, name == "eval" || name == "arguments" {
                    throw syntax("Cannot modify '" + name + "' in strict mode.", at: previousStart)
                }
                guard !optionalTarget && !program.optionalTargets.contains(program.code.count) else { throw Problem.js("SyntaxError") }
                let assignedName: String? = if case .name(let n) = program.code.last { n } else { nil }
                if op != "=" { emit(.readForUpdate) }
                let logical = ["&&=", "||=", "??="].contains(op)
                let test = logical ? emit(.logicalAssignment(String(op.dropLast()), 0)) : nil
                let rhs = program.code.count
                try value(1, depth: depth + 1)
                if let assignedName, op == "=" || logical { inferName(assignedName, from: rhs) }
                if op != "=" && !logical { emit(.binary(String(op.dropLast()))) }
                program.sourceAt[program.code.count] = lexer.source(expressionStart, previousEnd)
                emit(.assign)
                if let test { program.code[test] = .logicalAssignment(String(op.dropLast()), program.code.count) }
            } else {
                if reference { emit(.read) }
                if op == "?" {
                    let no = emit(.jumpIfFalse(0))
                    let prior = allowIn
                    allowIn = true
                    try value()
                    allowIn = prior
                    try expect(":")
                    let done = emit(.jump(0))
                    program.code[no] = .jumpIfFalse(program.code.count)
                    try value()
                    program.code[done] = .jump(program.code.count)
                } else if ["&&", "||", "??"].contains(op) {
                    if let logicalGroup, (logicalGroup == "??") != (op == "??") {
                        throw syntax("Unexpected token '" + op + "'. Coalescing and logical operators used together in the same expression; parentheses must be used to disambiguate.", at: previousStart)
                    }
                    logicalGroup = op
                    let branch = emit(.shortCircuit(op, 0))
                    try value(precedence + 1, depth: depth + 1, logical: op)
                    program.code[branch] = .shortCircuit(op, program.code.count)
                } else {
                    let rightStart = current.start
                    try value(op == "**" ? precedence : precedence + 1, depth: depth + 1)
                    let pc = emit(.binary(op), at: op == "in" ? rightStart : nil)
                    if op == "in" { program.sourceAt[pc] = lexer.source(expressionStart, previousEnd) }
                }
            }
            program.callTargets.remove(program.code.count)
            reference = false
        }
        return reference
    }

    private mutating func probeArrow(_ start: Int, asynchronous: Bool = false) throws -> Bool {
        var look = lexer, balance = 0, expressionStart = true
        var token = try scanDelimiter(current,&look,&expressionStart)
        while token != .end {
            if token == .symbol(")") {
                if balance == 0 { break }
                balance -= 1
            } else if token == .symbol("(") { balance += 1 }
            guard let scanned = try? look.next() else { return false }; token = try scanDelimiter(scanned,&look,&expressionStart)
        }
        guard token == .symbol(")") else { return false }
        let arrow = try look.next()
        if arrow.token == .symbol("=>") && !arrow.newlineBefore {
            let params = try parameters(until: .symbol(")"), asynchronous: asynchronous, arrow: true)
            try expect(")"); try expect("=>")
            let fn = try functionBody("", params, start: start, arrow: true, asynchronous: asynchronous)
            emit(.closure(fn))
            return true
        }
        return false
    }

    private mutating func groupOrArrow(_ start: Int, _ depth: Int, allowArrow: Bool) throws -> Bool {
        if allowArrow, try probeArrow(start) { return false }
        let previous = allowIn
        allowIn = true
        defer { allowIn = previous }
        var ref = try expression(1, depth: depth + 1)
        while try accept(",") {
            if ref { emit(.read) }
            emit(.discard)
            try value()
            program.callTargets.remove(program.code.count)
            ref = false
        }
        try expect(")")
        return ref
    }

    // JSC captures the home object's prototype before the key expression. It
    // checks an uninitialized receiver later for a write or update, at the
    // first operation that actually needs the receiver.
    private mutating func delaySuperReceiver() {
        guard case .superProperty(let distance) = program.code.last else { return }
        let base = program.code.count - 1 - distance
        program.code[base] = .superBase(checkThis:false)
    }

    private mutating func requireAssignmentTarget(_ reference: Bool, update: String? = nil) throws {
        if reference { delaySuperReceiver(); return }
        if case .importMeta = program.code.last {
            throw syntax("import.meta can't " + (update ?? "be the left hand side of an assignment expression."))
        }
        guard !program.strict && program.callTargets.contains(program.code.count)
                && !program.optionalTargets.contains(program.code.count) else { throw syntax("Left side of assignment is not a reference.") }
        emit(.invalidCallTarget)
    }

    private mutating func checkUpdateTarget() throws {
        if program.optionalTargets.contains(program.code.count) { throw Problem.js("SyntaxError") }
        if program.strict, case .name(let name) = program.code.last, name == "eval" || name == "arguments" {
            throw syntax("Cannot modify '" + name + "' in strict mode.", at: previousStart)
        }
    }

    private mutating func primary(_ depth: Int, allowArrow: Bool = false, allowPrivateIn: Bool = false) throws -> Bool {
        // Parentheses recurse into expression parsing. Keep the large set of
        // ungrouped primary cases off the stack across that recursive call.
        if current.token == .symbol("(") {
            let start = current.start
            try advance()
            return try groupOrArrow(start, depth, allowArrow: allowArrow)
        }
        return try ungroupedPrimary(depth, allowArrow: allowArrow, allowPrivateIn: allowPrivateIn)
    }

    private mutating func ungroupedPrimary(_ depth: Int, allowArrow: Bool, allowPrivateIn: Bool) throws -> Bool {
        let start = current.start, token = current.token
        if token == .symbol("/") || token == .symbol("/=") {
            let literal = try lexer.regularExpression(start)
            let re: JSRegExp
            do { re = try JSRegExp(Units(literal.pattern),Units(literal.flags)) }
            catch let error as RXSyntax {
                var lookahead = lexer
                invalidRegexLookahead = try lookahead.next()
                throw syntax(error.message(literal:true), at:start)
            }
            previousStart = start; previousEnd = literal.end
            current = try lexer.next()
            emit(.regex(re))
            return false
        }
        let templateEscapeError = current.templateEscapeError
        try advance()
        switch token {
        case .symbol("@"):
            guard let context = shellBuiltinRealm, case .word(let name) = current.token else { throw Problem.js("SyntaxError") }
            try advance()
            let value: Value
            if name == "undefined" { value = .undefined }
            else if ["Array","Object","Number","String","Symbol"].contains(name) || binaryConstructors.contains(name) { value = .constructor(name,context) }
            else if shellIntrinsicNames.contains(name) { value = .constructor("ShellIntrinsic." + name,context) }
            else { throw Problem.unsupported("shell builtin intrinsic @" + name) }
            emit(.shellBuiltinValue("\0" + name,value))
        case .number(let n): emit(.push(.number(n)))
        case .bigint(let n): emit(.push(.bigint(n)))
        case .string(let s): emit(.push(.string(s)))
        case .template(let head, resume: false, let last):
            guard let head else { throw syntax(templateEscapeError ?? "Invalid token",at:start) }
            emit(.push(.string(head)))
            var tail = last
            while !tail {
                try templateSubstitution()
                emit(.unary("toString"))
                emit(.binary("+"))
                guard case .template(let chunk, resume: true, let end) = current.token else { throw syntax(unexpectedToken) }
                guard let chunk else { throw syntax(current.templateEscapeError ?? "Invalid token") }
                try advance()
                emit(.push(.string(chunk))); emit(.binary("+"))
                tail = end
            }
        case .word("true"): emit(.push(.bool(true)))
        case .word("false"): emit(.push(.bool(false)))
        case .word("this"): emit(.thisValue)
        case .word("null"): emit(.push(.null))
        case .word("import"):
            var deferred = false
            if try accept(".") {
                if current.token == .word("meta"), current.end - current.start == 4 {
                    guard moduleGoal else { throw syntax("import.meta is only valid inside modules.") }
                    try advance(); emit(.importMeta); break
                }
                guard deferredImports, current.token == .word("defer"), current.end - current.start == 5 else {
                    throw syntax(unexpectedToken + ". \"import.\" can only be followed with " + (deferredImports ? "meta or defer." : "meta."))
                }
                try advance(); deferred = true
            }
            let prior = allowIn
            allowIn = true
            defer { allowIn = prior }
            guard try accept("(") else {
                throw syntax(current.token == .end ? unexpectedToken : unexpectedToken + ". import call expects one or two arguments.")
            }
            try value()
            if try accept(","), current.token != .symbol(")") { try value(); _ = try accept(",") }
            else { emit(.push(.undefined)) }
            guard try accept(")") else {
                throw syntax(current.token == .end ? unexpectedToken : unexpectedToken + ". import call expects one or two arguments.")
            }
            emit(.dynamicImport(deferred: deferred))
        case .word("await") where asyncBody:
            guard previousEnd - start == 5 else { throw Problem.js("SyntaxError") }
            if parsingFormals { throw syntax("Cannot use 'await' within a parameter default expression.", at:start) }
            try value(14, depth: depth + 1)
            emit(.awaitValue)
        case .word("async"):
            if previousEnd - start == 5 && !current.newlineBefore {
                if allowArrow, try accept("=>") {
                    emit(.closure(try functionBody("", Parameters(["async"]), start:start, arrow:true)))
                    return false
                }
                if current.token == .word("function") {
                    try advance()
                    emit(.closure(try function(named: false, asynchronous: true, start: start)))
                    return false
                }
                if allowArrow && current.token == .symbol("(") {
                    var probe = self
                    try probe.advance()
                    do {
                        if try probe.probeArrow(start, asynchronous:true) { self = probe; return false }
                    } catch {
                        diagnostic = probe.diagnostic
                        throw error
                    }
                } else if allowArrow, case .word(let arg) = current.token {
                    var look = lexer
                    let next = try look.next()
                    if next.token == .symbol("=>") && !next.newlineBefore {
                        if arg == "await" {
                            throw syntax(parsingFormals && asyncBody ? unexpectedToken : "Cannot use 'await' as a parameter name in an async function.")
                        }
                        if try Self.reserved.contains(arg) || invalidBinding(arg) { throw syntax(unexpectedToken) }
                        try advance(); try advance()
                        emit(.closure(try functionBody("", Parameters([arg]), start: start, arrow: true, asynchronous: true)))
                        return false
                    }
                }
            }
            emit(.name("async"))
            return true
        case .word("class"): try classDefinition(start: start, declaration: false)
        case .privateName(let name):
            let key = try usePrivate(name)
            guard allowPrivateIn, current.token == .word("in") else { throw Problem.js("SyntaxError") }
            try advance()
            try value(10)
            emit(.privateIn(key))
        case .word("super"):
            if current.token == .symbol("(") {
                guard allowsSuperCall else { throw syntax("super is not valid in this context.") }
                emit(.prepareSuper)
                let count = try arguments()
                let call = emit(.superCall(count))
                program.sourceAt[call] = lexer.source(start,previousEnd)
                emit(.bindSuper)
            } else {
                guard allowsSuper else { throw syntax("super is not valid in this context.") }
                let base = emit(.superBase(checkThis:true))
                if try accept(".") {
                    switch current.token {
                    case .word(let k), .escapedKeyword(let k): emit(.push(.string(Units(k.utf16))))
                    default: throw Problem.js("SyntaxError")
                    }
                    try advance()
                } else if try accept("[") { try sequence(); try expect("]") }
                else { throw Problem.js("SyntaxError") }
                emit(.superProperty(baseDistance:program.code.count - base))
                return true
            }
        case .word("function"):
            let fn = try function(named: false)
            emit(.closure(fn))
        case .symbol("{"): try object(depth)
        case .symbol("["):
            emit(.array)
            while !(try accept("]")) {
                if try accept(",") { emit(.arrayElement(false)); continue }
                let spread = try accept("...")
                try value()
                emit(spread ? .spreadArray : .arrayElement(true))
                if try accept("]") { break }
                try expect(",")
            }
        case .symbol("++"), .symbol("--"):
            let reference = try expression(14, depth: depth + 1)
            try requireAssignmentTarget(reference, update: "come after a prefix operator.")
            try checkUpdateTarget()
            emit(.update(token == .symbol("++") ? 1 : -1, prefix: true))
        case .symbol(let op) where ["+", "-", "!", "~"].contains(op):
            try value(14, depth: depth + 1)
            guard current.token != .symbol("**") else { throw Problem.js("SyntaxError") }
            emit(.unary(op), at:start)
        case .word(let op) where ["void", "typeof", "delete"].contains(op):
            let ref = try expression(14, depth: depth + 1)
            guard current.token != .symbol("**") else { throw Problem.js("SyntaxError") }
            if op == "delete", program.strict, ref, case .name = program.code.last { throw Problem.js("SyntaxError") }
            if op == "delete", case .privateProperty = program.code.last { throw Problem.js("SyntaxError") }
            if op == "delete", ref { delaySuperReceiver() }
            emit(.unary(op), at:start)
        case .word("new"):
            if current.token == .word("import") {
                var look = lexer
                let suffix = try look.next().token
                let deferred = try suffix == .symbol(".") && deferredImports && look.next().token == .word("defer")
                if suffix != .symbol(".") || deferred { try advance(); throw syntax("Cannot use new with import.") }
            }
            if try accept(".") {
                guard current.token == .word("target"), current.end - current.start == 6 else { throw Problem.js("SyntaxError") }
                guard newTargetAllowed else { throw syntax("new.target is only valid inside functions or static blocks.") }
                try advance()
                emit(.newTarget)
                break
            }
            try checkDepth(depth + statementDepth + expressionDepth)
            _ = try primary(depth + 1)
            while true {
                if case .template(_, resume: false, _) = current.token { try taggedTemplate() }
                else if case .symbol(let op) = current.token, op == "." || op == "[" { emit(.read); try member(op, depth: depth) }
                else { break }
            }
            guard current.token != .symbol("?.") else { throw Problem.js("SyntaxError") }
            emit(.prepareCall)
            let calleeEnd = previousEnd
            let count = current.token == .symbol("(") ? try arguments() : 0
            emit(.call(count, construct: true), at: calleeEnd)
            program.sourceAt[program.code.count-1] = lexer.source(start, previousEnd)
        case .word(let name):
            if initializer && name == "arguments" {
                throw syntax(staticBlock ? "Cannot use 'arguments' as an identifier in static block." :
                    "Unexpected identifier 'arguments'. Cannot reference 'arguments' in class field initializer.")
            }
            if name == "yield" && program.strict && !generatorBody {
                throw syntax(staticBlock ? "Unexpected keyword 'yield'. Cannot use 'yield' within static block." :
                    "Unexpected keyword 'yield'. Cannot use yield expression out of generator.")
            }
            if name == "enum" || name == "yield" && generatorBody { throw Problem.js("SyntaxError") }
            if try invalidReference(name) { throw Problem.js("SyntaxError") }
            if allowArrow && current.token == .symbol("=>") && !current.newlineBefore {
                try advance()
                let fn = try functionBody("", Parameters([name]), start: start, arrow: true)
                emit(.closure(fn))
                break
            }
            emit(.name(name))
            return true
        case .symbol(let token): throw syntax("Unexpected token '" + token + "'", at:start)
        default: throw Problem.js("SyntaxError")
        }
        return false
    }

    private mutating func object(_ depth: Int) throws {
        let prior = allowIn
        allowIn = true
        defer { allowIn = prior }
        emit(.object)
        var prototypeSetter = false
        if try accept("}") { return }
        repeat {
            if try accept("...") {
                try value()
                emit(.spreadObject)
                if try accept("}") { return }
                try expect(",")
                continue
            }
            let start = current.start
            var form = PropertyForm.data
            if (current.token == .word("get") || current.token == .word("set")) && current.end - current.start == 3 {
                var look = lexer
                if ![.symbol(":"), .symbol("("), .symbol("}"), .symbol(",")].contains(try look.next().token) {
                    form = current.token == .word("get") ? .getter : .setter
                    try advance()
                }
            }
            var asynchronous = false
            if form == .data && current.token == .word("async") {
                var look = lexer
                let next = try look.next()
                asynchronous = !next.newlineBefore && ![.symbol(":"), .symbol("("), .symbol(","), .symbol("}")].contains(next.token)
                if asynchronous {
                    if current.end - current.start != 5 { throw Problem.js("SyntaxError") }
                    try advance()
                }
            }
            if form != .data && current.token == .symbol("*") { throw syntax(unexpectedToken) }
            let generator = try accept("*")
            var keyName: String?
            var computedSlot: Int?
            var shorthand: String?
            if try accept("[") {
                try value()
                try expect("]")
                computedSlot = program.code.count
                emit(.read)
            } else {
                let key: Units
                switch current.token {
                case .word(let name): key = Units(name.utf16); shorthand = name
                case .escapedKeyword(let name): key = Units(name.utf16)
                case .string(let s): key = s
                case .number(let n): key = Units(numberText(n).utf16)
                case .bigint(let n): key = Units(n.string().utf16)
                case .symbol("..."): throw Problem.unsupported("object spread")
                default: throw syntax(unexpectedToken + ". Expected a property name.")
                }
                keyName = String(decoding: key, as: UTF16.self)
                emit(.push(.string(key)))
                try advance()
            }
            let method = try accept("(")
            if method {
                let params = try parameters(until: .symbol(")"), generator: generator, asynchronous: asynchronous, method: true)
                try expect(")")
                if form == .getter && params.count != 0 || form == .setter && params.count != 1 || form != .data && params.rest != nil {
                    throw Problem.js("SyntaxError")
                }
                let prefix = form == .getter ? "get " : form == .setter ? "set " : ""
                let fn = try functionBody(prefix + (keyName ?? ""), params, start: start, arrow: false, method: true, generator: generator, asynchronous: asynchronous)
                emit(.closure(fn))
            } else if form != .data || generator || asynchronous { throw syntax(unexpectedToken + ". Expected a parenthesis for argument list.") }
            else if try accept(":") {
                if keyName == "__proto__" {
                    guard !prototypeSetter else { throw syntax("Attempted to redefine __proto__ property.") }
                    prototypeSetter = true; form = .prototype
                }
                let rhs = program.code.count
                try value(depth: depth + 1)
                if form != .prototype, inferName(keyName, from:rhs), let computedSlot { program.code[computedSlot] = .computedKey }
            } else if shorthand == "yield", program.strict || generatorBody {
                throw syntax("Cannot use 'yield' as a shorthand property name in " + (program.strict ? "strict mode." : "a generator function."), at:previousStart)
            } else if let shorthand, try !invalidReference(shorthand) {
                if current.token != .symbol("}") && current.token != .symbol(",") {
                    throw syntax(unexpectedToken + ". Expected a ':' following the property name '" + shorthand + "'.")
                }
                emit(.name(shorthand)); emit(.read)
            } else { throw Problem.js("SyntaxError") }
            emit(.defineProperty(form, method: method))
            if try accept("}") { return }
            try expect(",")
        } while !(try accept("}"))
    }
}

extension Parser {
    private mutating func usePrivate(_ name: String) throws -> Units {
        let key = Units(name.utf16)
        if privateUses.isEmpty {
            guard enclosingPrivate.contains(key) else { throw Problem.js("SyntaxError") }
        } else { privateUses[privateUses.count - 1].insert(key) }
        return key
    }

    private func elementWord(_ word: String) throws -> Bool {
        guard current.token == .word(word), current.end - current.start == word.utf8.count else { return false }
        var look = lexer
        let next = try look.next()
        if next.token == .symbol("*") && (word == "get" || word == "set") { return false }
        return ![.symbol("("), .symbol("="), .symbol(";"), .symbol("}")].contains(next.token)
    }

    private mutating func classDefinition(start: Int, declaration: Bool) throws {
        let outerStrict = program.strict, outerIn = allowIn
        let strictStart = program.code.count
        defer { if !outerStrict { program.strictRegions.append(strictStart..<program.code.count) } }
        program.strict = true
        allowIn = true
        defer { program.strict = outerStrict; allowIn = outerIn }
        var name = ""
        if declaration || (current.token != .word("extends") && current.token != .symbol("{")) {
            if declaration && current.token == .symbol("{") { throw syntax("Class statements must have a name.") }
            if declaration, case .word(let word) = current.token, Self.reserved.contains(word) { throw syntax("Cannot use the keyword '" + word + "' as a class name.") }
            if current.token == .word("yield") {
                throw syntax(declaration ? "Cannot use 'yield' as a class name in strict mode." : "Unexpected keyword 'yield'. Expected opening '{' at the start of a class body.")
            }
            name = try identifier()
            if ["eval","arguments","let","yield","static","enum","implements","interface","package","private","protected","public"].contains(name) {
                throw Problem.js("SyntaxError")
            }
            if declaration { try declare(name, .mutable, as:"class") }
        }
        emit(.enter(name.isEmpty ? [:] : [Units(name.utf16): .constant]))
        let derived = current.token == .word("extends")
        if derived { try advance(); try value(14) }
        else { emit(.push(.undefined)) }
        let begin = emit(.push(.undefined))
        try expect("{")
        privateUses.append([])
        var privateDeclarations: [Units: (Bool, Set<PropertyForm>)] = [:]
        var privateKinds: [Units:PrivateKind] = [:]
        var constructor: FunctionCode?
        while !(try accept("}")) {
            if try accept(";") { continue }
            let elementStart = current.start
            let isStatic = try elementWord("static")
            if isStatic { try advance() }
            if isStatic && current.token == .symbol("{") {
                let code = try functionBody("", Parameters(), start: elementStart, arrow: false, method: true, blockInitializer: true)
                emit(.push(.undefined))
                emit(.classElement(.block(code), isStatic: true, isPrivate: false))
                continue
            }
            let methodStart = current.start
            var form = PropertyForm.data
            if try elementWord("get") { form = .getter; try advance() }
            else if try elementWord("set") { form = .setter; try advance() }
            var asynchronous = false
            if form == .data, current.token == .word("async"), try elementWord("async") {
                var look = lexer
                asynchronous = try !look.next().newlineBefore
                if asynchronous {
                    if current.end - current.start != 5 { throw Problem.js("SyntaxError") }
                    try advance()
                }
            }
            let generator = try accept("*")
            if generator && form != .data { throw Problem.js("SyntaxError") }
            var literal: Units?
            var isPrivate = false
            if try accept("[") { try value(); try expect("]") }
            else {
                let key: Units
                switch current.token {
                case .word(let s), .escapedKeyword(let s): key = Units(s.utf16)
                case .privateName(let s): key = Units(s.utf16); isPrivate = true
                case .number(let n): key = Units(numberText(n).utf16)
                case .bigint(let n): key = Units(n.string().utf16)
                case .string(let s): key = s
                default: throw Problem.js("SyntaxError")
                }
                literal = key
                emit(.push(.string(key)))
                try advance()
            }
            if isPrivate, let key = literal {
                guard key != Units("constructor".utf16) else { throw Problem.js("SyntaxError") }
                if let (priorStatic, forms) = privateDeclarations[key] {
                    guard priorStatic == isStatic, form != .data, !forms.contains(.data), !forms.contains(form) else { throw Problem.js("SyntaxError") }
                }
                privateKinds[key] = current.token == .symbol("(") ? (isStatic ? .staticMethod : .instanceMethod) : .field
                privateDeclarations[key, default: (isStatic, [])].1.insert(form)
            }
            if isStatic && !isPrivate && literal == Units("prototype".utf16) { throw Problem.js("SyntaxError") }
            let ctor = !isStatic && !isPrivate && literal == Units("constructor".utf16)
            if try accept("(") {
                let params = try parameters(until: .symbol(")"), generator: generator, asynchronous: asynchronous, method: true, derived: ctor && derived)
                try expect(")")
                if form == .getter && (params.count != 0) || form == .setter && (params.count != 1 || params.rest != nil) {
                    throw Problem.js("SyntaxError")
                }
                let code = try functionBody("", params, start: methodStart, arrow: false, method: true, generator: generator, asynchronous: asynchronous, derivedConstructor: ctor && derived)
                if ctor {
                    guard !asynchronous, !generator, constructor == nil, form == .data else { throw Problem.js("SyntaxError") }
                    constructor = code
                    emit(.discard)
                } else { emit(.classElement(.method(code, form), isStatic: isStatic, isPrivate: isPrivate)) }
            } else {
                if asynchronous { throw syntax(unexpectedToken + ". Expected an opening '(' before a async method's parameter list.") }
                if form != .data {
                    throw syntax(unexpectedToken + ". Expected a parameter list for " + (form == .getter ? "getter" : "setter") + " definition.")
                }
                guard !generator, form == .data, literal != Units("constructor".utf16) else { throw Problem.js("SyntaxError") }
                let fieldName = literal.map { isPrivate ? [35] + $0 : $0 }
                let code = try accept("=") ? try functionBody("", Parameters(), start: methodStart, arrow: false, method: true, field: true, literalFieldName:fieldName) : nil
                emit(.classElement(.field(code), isStatic: isStatic, isPrivate: isPrivate))
                try terminator(afterClassField:true)
            }
        }
        guard let uses = privateUses.popLast() else { throw InterpreterFault.invalidProgram }
        let declared = Set(privateDeclarations.keys)
        for key in uses.subtracting(declared) { _ = try usePrivate(String(decoding: key, as: UTF16.self)) }
        let source = lexer.source(start, previousEnd)
        let code = constructor ?? FunctionCode(name: name, source: source, parameters: Parameters(),
            executable: ExecutableProgram(Program(code: derived ? [.forwardSuper, .bindSuper, .discard] : [], strict: true)), arrow: false, constructible: true)
        let named = code.updating { $0.name = name; $0.source = source; $0.constructible = true }
        program.code[begin] = .beginClass(named, derived: derived, privateNames: privateKinds)
        emit(.finishClass(name))
        emit(.leave)
        if declaration {
            if exportingDeclaration && functionDepth == 0 && blocks.isEmpty { try addExport(Units(name.utf16),.local(Units(name.utf16)),declaration:"class") }
            emit(.initialize(name))
        }
    }
}

extension Parser {
    private mutating func inlineExpression(_ expression: Program, reference: Bool = false) {
        let start = program.code.count
        let code = reference ? expression.code[...] : expression.code.dropLast()
        for i in code.indices {
            let pc = emit(code[i].relocated(by:start), at:expression.offsets.indices.contains(i) ? expression.offsets[i] : nil)
            program.sourceAt[pc] = expression.sourceAt[i]
            program.calleeAt[pc] = expression.calleeAt[i]
        }
    }

    private mutating func prepareTarget(_ target: BindingPattern) -> Bool {
        switch target {
        case .reference(let expression): inlineExpression(expression, reference: true); return true
        case .fallback(let target, _): return prepareTarget(target)
        default: return false
        }
    }

    private mutating func emitBinding(_ target: BindingPattern, initialize: Bool, prepared: Bool = false) {
        if !prepared, prepareTarget(target) { emit(.swap) }
        switch target {
        case .name(let name):
            if initialize { emit(.initialize(name)) } else { emit(.storeName(name, GlobalName(Units(name.utf16)))) }
        case .reference:
            emit(.assign); emit(.discard)
        case .fallback(let inner, let initializer):
            let skip = emit(.skipDefault(0))
            inlineExpression(initializer)
            program.code[skip] = .skipDefault(program.code.count)
            emitBinding(inner, initialize: initialize, prepared: true)
        case .array(let items, let rest, let source):
            program.sourceAt[program.code.count] = source
            emit(.iterate(keys: false))
            for item in items {
                let hasRef = item.map { prepareTarget($0) } ?? false
                emit(.patternNext(reference: hasRef, rest: false))
                if let item { emitBinding(item, initialize: initialize, prepared: true) }
                else { emit(.discard) }
            }
            if let rest {
                let hasRef = prepareTarget(rest)
                emit(.patternNext(reference: hasRef, rest: true))
                emitBinding(rest, initialize: initialize, prepared: true)
            }
            emit(.closeIteration)
        case .object(let items, let rest):
            let firstKey: Units?
            if case .literal(let key)? = items.first?.0 { firstKey = key } else { firstKey = nil }
            emit(.patternObject(firstKey:firstKey))
            for (key, item) in items {
                var privateKey: Units?
                switch key {
                case .literal(let k): emit(.push(.string(k)))
                case .computed(let expression): inlineExpression(expression)
                case .builtinPrivate(let k): privateKey = k
                }
                if privateKey == nil { emit(.patternKey) }
                let hasRef = prepareTarget(item)
                emit(.patternProperty(reference:hasRef,rest:false,builtinPrivate:privateKey))
                emitBinding(item, initialize: initialize, prepared: true)
            }
            if let rest {
                let hasRef = prepareTarget(rest)
                emit(.patternProperty(reference: hasRef, rest: true))
                emitBinding(rest, initialize: initialize, prepared: true)
            }
            emit(.discard)
        }
    }
}

extension Parser {
    private mutating func expectedModuleToken(_ expectation: String) -> Problem {
        switch current.token {
        case .end, .invalid: return syntax(unexpectedToken)
        default: return syntax(unexpectedToken + ". " + expectation)
        }
    }

    private mutating func moduleName(_ expectation: String = "Expected an attribute key.") throws -> Units {
        let text: Units
        switch current.token {
        case .word(let name), .escapedKeyword(let name): text = Units(name.utf16)
        case .string(let s):
            guard String(decoding:s,as:UTF16.self).utf16.elementsEqual(s) else { throw expectedModuleToken("Expected a well-formed-unicode string for the module export name.") }
            text = s
        default: throw expectedModuleToken(expectation)
        }
        try advance(); return text
    }

    private mutating func word(_ spelling: String, expectation: String? = nil) throws {
        guard current.token == .word(spelling), current.end - current.start == spelling.utf8.count else { throw expectation.map { expectedModuleToken($0) } ?? syntax(unexpectedToken) }
        try advance()
    }

    private mutating func moduleRequest(from: Bool, deferred: Bool = false, exporting: Bool = false) throws -> ModuleRequest {
        if from { try word("from", expectation:exporting ? "Expected 'from' before exported module name." : "Expected 'from' before imported module name.") }
        guard case .string(let text) = current.token else { throw expectedModuleToken("Imported modules names must be string literals.") }
        try advance()
        var attributes: [Units: Units] = [:], firstUnsupported: Units?
        if current.token == .word("with") {
            try advance(); try expect("{")
            while current.token != .symbol("}") {
                let keyToken = unexpectedToken, offset = current.start
                switch current.token {
                case .word, .escapedKeyword, .string: break
                default: throw syntax(unexpectedToken + ". Expected an attribute key.")
                }
                let key = try moduleName()
                if attributes[key] != nil {
                    throw syntax(keyToken + ". A duplicate key for import attributes '" + String(decoding:key,as:UTF16.self) + "'.", at:offset)
                }
                try expect(":")
                guard case .string(let v) = current.token else { throw syntax(unexpectedToken + ". Expected an attribute value.") }
                if firstUnsupported == nil && key != Units("type".utf16) { firstUnsupported = key }
                attributes[key] = v; try advance()
                if try !accept(",") { break }
            }
            try expect("}")
        }
        if let unsupported = firstUnsupported {
            throw syntax("Import attribute \"" + String(decoding:unsupported,as:UTF16.self) + "\" is not supported")
        }
        let request = ModuleRequest(specifier: text, attributes: attributes, deferred: deferred)
        if !program.moduleInfo.requests.contains(request) { program.moduleInfo.requests.append(request) }
        return request
    }

    private mutating func addExport(_ name: Units, _ binding: ModuleExport, declaration: String? = nil) throws {
        if program.moduleInfo.exports[name] != nil {
            switch declaration {
            case "default": throw syntax("Only one 'default' export is allowed.")
            case "class", "function", "async function":
                throw syntax("Cannot export a duplicate " + (declaration == "class" ? "class" : "function") + " name: '" + String(decoding:name,as:UTF16.self) + "'.")
            default: throw syntax("Cannot export a duplicate name '" + String(decoding:name,as:UTF16.self) + "'.")
            }
        }
        program.moduleInfo.exports[name] = binding
    }

    private mutating func importDeclaration() throws {
        try advance()
        if case .string = current.token { _ = try moduleRequest(from: false); try terminator(); return }
        var deferred = false
        if deferredImports, current.token == .word("defer"), current.end - current.start == 5 {
            var look = lexer
            if try look.next().token == .symbol("*") { deferred = true; try advance() }
        }
        var imports: [(local: Units, imported: Units?)] = []
        func reservedBinding(_ name: String) -> Bool {
            Self.reserved.contains(name) || ["enum","implements","interface","package","private","protected","public","static"].contains(name)
        }
        func register(_ local: Units, _ imported: Units?, at offset: Int) throws {
            let name = String(decoding:local,as:UTF16.self)
            if name == "eval" || name == "arguments" { throw syntax("Cannot declare an imported binding named " + name + " in strict mode.",at:offset) }
            if program.bindings[local] != nil { throw syntax("Cannot declare an imported binding name twice: '" + name + "'.",at:offset) }
            try declare(name,.constant,as:"import")
            imports.append((local,imported))
        }
        func binding() throws -> (Units,Int) {
            guard case .word(let name) = current.token, !reservedBinding(name) else {
                throw expectedModuleToken("Expected a variable name for the import declaration.")
            }
            let offset = current.start
            try checkContextualBinding(name,kind:"import")
            if name == "let" { throw expectedModuleToken("Expected a variable name for the import declaration.") }
            try advance()
            return (Units(name.utf16),offset)
        }
        var bindings = true
        if case .word(let name) = current.token, !reservedBinding(name) {
            let (local,start) = try binding()
            try register(local,Units("default".utf16),at:start)
            bindings = try accept(",")
        }
        if bindings {
            if try accept("*") {
                try word("as",expectation:"Expected 'as' before imported binding name.")
                let (local,start) = try binding()
                try register(local,nil,at:start)
            } else {
                guard try accept("{") else { throw expectedModuleToken("Expected namespace import or import list.") }
                while current.token != .symbol("}") {
                    let token = current.token, start = current.start
                    let key = try moduleName("Expected an imported name or a module export name string for the import declaration.")
                    if current.token == .word("as") {
                        try word("as")
                        let (local,offset) = try binding()
                        try register(local,key,at:offset)
                    } else {
                        if case .string = token { throw expectedModuleToken("Expected 'as' after the module export name string.") }
                        guard case .word(let name) = token, !reservedBinding(name), name != "let" else { throw syntax("Cannot use keyword as imported binding name.") }
                        try checkContextualBinding(name,kind:"import",at:start)
                        try register(key,key,at:start)
                    }
                    if try !accept(",") { break }
                }
                try expect("}")
            }
        }
        let request = try moduleRequest(from:true,deferred:deferred)
        for (local, imported) in imports { program.moduleInfo.imports[local] = ModuleImport(request:request,name:imported) }
        try terminator()
    }

    private mutating func exportDeclaration() throws {
        try advance()
        if try accept("*") {
            var name: Units?
            if current.token == .word("as") { try word("as"); name = try moduleName("Expected an exported name or a module export name string for the export declaration.") }
            let request = try moduleRequest(from:true,exporting:true)
            if let name { try addExport(name, .external(ModuleImport(request: request, name: nil))) }
            else { program.moduleInfo.stars.append(request) }
            try terminator(); return
        }
        if try accept("{") {
            var names: [(Units, Units, Token)] = []
            while current.token != .symbol("}") {
                let token = current.token, local = try moduleName("Expected a variable name or a module export name string for the export declaration.")
                var name = local
                if current.token == .word("as") { try word("as"); name = try moduleName("Expected an exported name or a module export name string for the export declaration.") }
                names.append((local, name, token))
                if try !accept(",") { break }
            }
            try expect("}")
            let request = try current.token == .word("from") ? moduleRequest(from:true,exporting:true) : nil
            for (local, name, token) in names {
                if let request { try addExport(name, .external(ModuleImport(request: request, name: local))) }
                else {
                    if case .string = token { throw syntax("Cannot use module export names if they reference variable names in the current module.") }
                    guard case .word(let spelling) = token, !Self.reserved.contains(spelling), !["await","yield","enum","let","implements","interface","package","private","protected","public","static"].contains(spelling) else { throw syntax("Cannot use keyword as exported variable name.") }
                    try addExport(name, .local(local))
                }
            }
            try terminator(); return
        }
        if current.token == .word("default") {
            try advance()
            if [.word("var"), .word("const")].contains(current.token) { throw Problem.js("SyntaxError") }
            let hidden = "*default*", label = Units("default".utf16)
            let async = try current.token == .word("async") && startsAsyncFunction()
            if current.token == .word("function") || async {
                let start = current.start
                if async { try advance() }
                try advance()
                var fn = try function(named: false, asynchronous: async, start: start)
                if fn.name.isEmpty { fn = fn.updating { $0.name = hidden; $0.inferredName = label } }
                try declareFunction(fn); try addExport(label,.local(Units(fn.name.utf16)),declaration:"default"); return
            }
            if current.token == .word("class") {
                var look = lexer
                if case .word(let name) = try look.next().token, name != "extends" {
                    let start = current.start; try advance()
                    try classDefinition(start: start, declaration: true)
                    try addExport(label,.local(Units(name.utf16)),declaration:"default"); return
                }
                let start = current.start, offset = program.code.count
                try advance(); try classDefinition(start: start, declaration: false); inferName("default", from: offset)
            } else {
                let start = program.code.count
                try value(); inferName("default", from:start); try terminator(expectation:"Expected a ';' following a targeted export declaration.")
            }
            try addExport(label,.local(Units(hidden.utf16)),declaration:"default"); try declare(hidden,.constant); emit(.initialize(hidden))
            return
        }
        guard try [.word("var"),.word("let"),.word("const"),.word("class"),.word("function")].contains(current.token) || (current.token == .word("async") && startsAsyncFunction()) else { throw expectedModuleToken("Expected either a declaration or a variable statement.") }
        exportingDeclaration = true
        defer { exportingDeclaration = false }
        try statement()
    }
}

// Weak references keep an eval cache from extending the lifetime of a script.
// Source offsets must agree so stack locations and nested source slices stay
// exact. Compiled instructions hold no activation or guest function identity.
final class EvalDeclarationCache {
    struct Context: Equatable {
        let origin: Units?
        let limit: Int
        let resources, deferred: Bool
    }
    private struct Entry {
        weak var function: FunctionCode?
        let nameRange: Range<Int>
        let context: Context
    }
    private var entries: [Entry] = []

    func lookup(_ source: Units, nameRange: Range<Int>, context: Context) -> FunctionCode? {
        for entry in entries where entry.nameRange == nameRange && entry.context == context {
            guard let function = entry.function else { continue }
            let old = function.source.base
            if old.count == source.count, old.matches(source,in:0..<nameRange.lowerBound),
               old.matches(source,in:nameRange.upperBound..<source.count) {
                return function
            }
        }
        return nil
    }

    func insert(_ function: FunctionCode, nameRange: Range<Int>, context: Context) {
        entries.removeAll { $0.function == nil || $0.function?.executable === function.executable }
        if entries.count == 4 { entries.removeFirst() }
        entries.append(Entry(function:function,nameRange:nameRange,context:context))
    }
}

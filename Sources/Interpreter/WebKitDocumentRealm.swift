#if os(macOS)
import Foundation

/// WebCore supplies NSStrings so ECMAScript can observe each UTF-16 code unit,
/// including unpaired surrogates.
private func webKitCodeUnits(_ text: NSString) -> Units {
    Units((0..<text.length).map { text.character(at: $0) })
}

@objc(WebJavaSwiftCoreImmediateType)
public enum WebKitImmediateType: Int {
    case undefined, null, boolean, number, other
}

/// The 64-bit JSValueRef ABI carries these primitives by value. Object and
/// string references belong to their originating context.
@objc(WebJavaSwiftCoreImmediateValue)
public final class WebKitImmediateValue: NSObject {
    private static let numberTag: UInt64 = 0xfffe_0000_0000_0000
    private static let doubleOffset: UInt64 = 1 << 49
    @objc public static let nullValue: UInt64 = 2
    @objc public static let undefinedValue: UInt64 = 10

    @objc(booleanValue:)
    public static func booleanValue(_ value: Bool) -> UInt64 { value ? 7 : 6 }

    @objc(numberValue:)
    public static func numberValue(_ value: Double) -> UInt64 {
        if value.bitPattern != (-0.0).bitPattern, let integer = Int32(exactly: value) {
            return numberTag | UInt64(UInt32(bitPattern: integer))
        }
        let bits = value.isNaN ? 0x7ff8_0000_0000_0000 : value.bitPattern
        return bits &+ doubleOffset
    }

    @objc(typeOfValue:)
    public static func type(of bits: UInt64) -> WebKitImmediateType {
        switch bits {
        case undefinedValue: .undefined
        case 0, nullValue: .null
        case booleanValue(false), booleanValue(true): .boolean
        default: bits & numberTag == 0 ? .other : .number
        }
    }
}

@objc(WebJavaSwiftCoreSyntaxRecovery)
public enum WebKitSyntaxRecovery: Int {
    case irrecoverable, recoverable, unterminatedLiteral
}

@objc(WebJavaSwiftCoreSyntaxDiagnostic)
public final class WebKitSyntaxDiagnostic: NSObject {
    @objc public let kind: WebKitSyntaxRecovery
    @objc public let message: String
    @objc public let startOffset: Int
    @objc public let endOffset: Int

    private init(_ kind: WebKitSyntaxRecovery, _ message: String, _ range: Range<Int>) {
        self.kind = kind
        self.message = message
        startOffset = range.lowerBound
        endOffset = range.upperBound
    }

    /// Parse without executing code or creating a global object.
    @objc(checkScript:hasStackSpace:)
    public static func checkScript(_ source: NSString, hasStackSpace: @escaping () -> Bool) -> WebKitSyntaxDiagnostic? {
        do {
            var parser = try Parser(webKitCodeUnits(source), nestingLimit: 128, hasParserStackSpace: hasStackSpace)
            do { _ = try parser.parse() }
            catch Problem.js("SyntaxError", nil) {
                let (recovery, message, range) = parser.inspectorSyntaxDiagnostic
                let kind: WebKitSyntaxRecovery = switch recovery {
                case .irrecoverable: .irrecoverable
                case .recoverable: .recoverable
                case .unterminatedLiteral: .unterminatedLiteral
                }
                return WebKitSyntaxDiagnostic(kind, message, range)
            }
            return nil
        } catch {
            return WebKitSyntaxDiagnostic(.irrecoverable, String(describing: error), 0..<0)
        }
    }
}

@objc(WebJavaSwiftCoreLanguageTag)
public final class WebKitLanguageTag: NSObject {
    @objc(isStructurallyValid:)
    public static func isStructurallyValid(_ text: String) -> Bool {
        (try? LocaleIdentifier(text, maximumBytes: nil)) != nil
    }
}

@objc(WebJavaSwiftCoreNumber)
public final class WebKitNumber: NSObject {
    @objc(fromString:)
    public static func fromString(_ string: NSString) -> Double { stringToNumber(webKitCodeUnits(string)) }
}

/// An import map belongs to a single module environment. Only parsing needs
/// a temporary interpreter realm to read JSON. Resolutions use the stored map.
@objc(WebJavaSwiftCoreImportMap)
public final class WebKitImportMap: NSObject {
    private var map = BrowserImportMap()

    @objc(parseSource:baseURL:parseURL:report:)
    public static func parse(_ source: NSString, baseURL: String, parseURL: (String, String?) -> String?,
                             report: (String, Bool) -> Void) -> WebKitImportMap? {
        guard let parsed = BrowserImportMap.parse(webKitCodeUnits(source), base: baseURL, realm: JavaScriptRealm(),
                                                  parse: parseURL, report: report) else { return nil }
        let result = WebKitImportMap()
        result.map = parsed
        return result
    }

    @objc(mergeMap:report:)
    public func merge(_ new: WebKitImportMap, report: (String, Bool) -> Void) {
        map.merge(new.map, report: report)
    }

    @objc(resolve:baseURL:parseURL:)
    public func resolve(_ key: NSString, baseURL: String, parseURL: (String, String?) -> String?) -> String? {
        map.resolve(webKitCodeUnits(key), base: baseURL, remember: true, parse: parseURL)
    }

    @objc(recordResolution:from:)
    public func recordResolution(_ key: NSString, from referrer: NSString) {
        map.recordResolution(webKitCodeUnits(key), from: webKitCodeUnits(referrer))
    }

    @objc(integrityCodeUnitsForURL:)
    public func integrityCodeUnits(for url: String) -> [UInt16]? { map.integrityForURL(url).map(Array.init) }
}

/// Used by HTML form validation without constructing a JavaScript realm.
@objc(WebJavaSwiftCoreFormPattern)
public final class WebKitFormPattern: NSObject {
    private let expression: JSRegExp

    @objc(initWithPattern:flags:)
    public init?(pattern: NSString, flags: String) {
        guard let expression = try? JSRegExp(webKitCodeUnits(pattern), Units(flags.utf16), entireInput: true) else { return nil }
        self.expression = expression
    }

    @objc(matches:)
    public func matches(_ value: NSString) -> Bool {
        let units = webKitCodeUnits(value)
        let input = RXInput(units, unicode: expression.flags.unicode)
        guard let captures = try? expression.match(input, at: 0, sticky: true) else { return false }
        return captures.first == .some(0..<units.count)
    }
}

/// Compiles a native WebKit client's ECMAScript expression without creating a VM.
@objc(WebJavaSwiftCoreRegularExpression)
public final class WebKitRegularExpression: NSObject {
    private let expression: JSRegExp

    @objc(initWithPattern:flags:entireInput:)
    public init?(pattern: NSString, flags: String, entireInput: Bool) {
        guard let expression = try? JSRegExp(webKitCodeUnits(pattern), Units(flags.utf16), entireInput: entireInput) else { return nil }
        self.expression = expression
    }

    @objc(parseContentRule:emit:)
    public static func parseContentRule(_ pattern: NSString, emit: (WebKitFilterToken, UInt32, UInt32) -> Void) -> Bool {
        guard pattern.length <= 1024 * 1024 else { return false }
        do {
            var parser = try ContentRulePattern(webKitCodeUnits(pattern))
            try parser.parse(emit)
            return true
        } catch { return false }
    }

    private func firstRange(_ input: RXInput, from offset: Int) -> Range<Int>? {
        guard let captures = try? expression.match(input, at: offset, sticky: false) else { return nil }
        return captures[0]
    }

    @objc(firstMatchInString:fromOffset:)
    public func firstMatch(in text: NSString, from offset: Int) -> NSRange {
        guard offset >= 0, offset <= text.length,
              let range = firstRange(RXInput(webKitCodeUnits(text), unicode: expression.flags.unicode), from: offset) else {
            return NSRange(location: NSNotFound, length: 0)
        }
        return NSRange(location: range.lowerBound, length: range.count)
    }

    /// Keep the earliest start among matches with the rightmost end. Matches
    /// may overlap. Advance by a code point in Unicode mode to guarantee progress.
    @objc(lastMatchInString:)
    public func lastMatch(in text: NSString) -> NSRange {
        let units = webKitCodeUnits(text)
        let input = RXInput(units, unicode: expression.flags.unicode)
        var last: Range<Int>?
        var offset = 0
        while offset <= units.count, let range = firstRange(input, from: offset) {
            if last.map({ $0.upperBound < range.upperBound }) ?? true {
                last = range
            }
            offset = range.lowerBound + 1
            if expression.flags.unicode, offset < units.count,
               (0xd800...0xdbff).contains(units[offset - 1]), (0xdc00...0xdfff).contains(units[offset]) {
                offset += 1
            }
        }
        return last.map { NSRange(location: $0.lowerBound, length: $0.count) } ?? NSRange(location: NSNotFound, length: 0)
    }

    /// The first range is the full match. A nonparticipating group has NSNotFound
    /// as its location, distinct from an empty group at a valid input position.
    @objc(captureRangesInString:fromOffset:)
    public func captureRanges(in text: NSString, from offset: Int) -> [NSValue]? {
        guard offset >= 0, offset <= text.length else { return nil }
        let input = RXInput(webKitCodeUnits(text), unicode: expression.flags.unicode)
        guard let captures = try? expression.match(input, at: offset, sticky: false) else { return nil }
        return captures.map { capture in
            NSValue(range: capture.map { NSRange(location: $0.lowerBound, length: $0.count) }
                ?? NSRange(location: NSNotFound, length: 0))
        }
    }
}

@objc(WebJavaSwiftCoreConsoleFrame)
public final class WebKitConsoleFrame: NSObject {
    @objc public let functionName: String
    @objc public let sourceURL: String
    @objc public let line: UInt32
    @objc public let column: UInt32

    init(_ site: JavaScriptRealm.StackSite) {
        functionName = site.name
        sourceURL = site.source
        line = UInt32(clamping: site.line)
        column = UInt32(clamping: site.column)
    }
}

/// Confined to the execution thread of one WebCore document, worker, or worklet.
@objc(WebJavaSwiftCoreDocumentRealm)
public final class WebKitDocumentRealm: NSObject {
    private let realm = JavaScriptRealm(webAssembly:false)

    /// WebCore supplies the process capability and the live CSP for this execution context.
    @objc(configureWebAssemblyWithPolicy:)
    public func configureWebAssembly(policy: @escaping () -> String?) {
        realm.wasmCompilationPolicy = policy
        if !realm.webAssemblyEnabled {
            realm.webAssemblyEnabled = true
            realm.installWebAssembly()
        }
    }
    private var importMap = BrowserImportMap()
    private var depth = 0
    private var isCollecting = false

    /// WebCore supplies the bounds of the current document, worker, or worklet thread.
    @objc(configureParserStackCheck:)
    public func configureParserStackCheck(_ available: @escaping () -> Bool) {
        realm.hasParserStackSpace = available
        realm.parserNestingLimit = 128
    }

    @objc public var liveObjectCount: UInt { UInt(realm.heap.liveCount) }

    @objc public func collectGarbage() {
        realm.heap.collectionRequested = true
        // A native DOM callback can ask for a collection while guest values
        // are held in Swift locals. The interpreter honors it at a safepoint.
        guard depth == 0, !isCollecting else { return }
        isCollecting = true
        defer { isCollecting = false }
        realm.collectObjects()
    }

    private var webCoreCheckpointScheduled = false
    // WebCore captures only gestures that its promise propagation policy permits.
    // The returned block restores the previous gesture as soon as the job exits.
    typealias MicrotaskGesture = (() -> Void) -> Void
    private var captureMicrotaskGesture: (() -> MicrotaskGesture?)?

    @objc(configureMicrotaskGestureCapture:)
    public func configureMicrotaskGestureCapture(_ capture: @escaping () -> ((() -> Void) -> Void)?) {
        captureMicrotaskGesture = capture
    }

    func jobWithUserGesture(_ work: @escaping PromiseJob) -> PromiseJob {
        guard let runWithGesture = captureMicrotaskGesture?() else { return work }
        return { realm in
            var result: Result<Void, Error>?
            runWithGesture { result = Result { try work(realm) } }
            guard let result else { throw InterpreterFault.invalidProgram }
            try result.get()
        }
    }
    private var nextID = 1
    private var sources: [ModuleID: String] = [:]
    private var moduleRequests: [ModuleID: [ModuleID]] = [:]
    private enum ModuleFailure { case fetch, parse(String) }
    private var moduleFailures: [ModuleID: ModuleFailure] = [:]
    private var pendingModuleSources: [ModuleID: [([ModuleID]?, String?) -> Void]] = [:]
    private var responseURLs: [String: String] = [:]
    private typealias Fetch = (String, Bool, @escaping (String?) -> Void) -> Void
    private var fetchers: [String: Fetch] = [:]
    private var findElement: ((String) -> Int64)?
    private var clickElement: ((Int64) -> Void)?
    private var listen: ((Int64, String, Int, Bool, Bool, Int, Bool) -> (() -> Void)?)?
    private var targets: [Int64: Value] = [:]
    private var messageHandlers: WebKitMessageHandlers?
    private var applicationResults: [WebKitResultGraph] = []
    private var identifiers: [Int: (key: Int64, nodeType: Int, htmlInterface: String?)] = [:]
    private struct Listener {
        let target: Int64, type: String, callback: Value, capture: Bool, once: Bool, attribute: Bool
        let remove: () -> Void
    }
    private var listeners: [Int: Listener] = [:]
    private struct TimerCallback {
        let callback: Value, arguments: [Value], source: String?, origin: String, repeating: Bool
    }
    private var timers: [Int32: TimerCallback] = [:]
    private var scheduleTimer: ((Int32, Bool) -> Int32)?
    private var cancelTimer: ((Int32) -> Void)?
    private var activeEvents: [Int: (String) -> Bool] = [:]
    private var nodePrototype: Value = .undefined
    private var characterDataPrototype: Value = .undefined
    private var documentTypePrototype: Value = .undefined
    private var fragmentPrototype: Value = .undefined
    private var lookupNode: ((Int64) -> WebDOMResult)?
    private var documentPrototype: Value = .undefined
    private var nodeListPrototype: Value = .undefined
    private var childLists: [Int64: (id: Int, original: ReadWitness)] = [:]
    private var nodeOwners: [Int64: AnyObject] = [:]
    private var originalWrappers: [Int64: ReadWitness] = [:]
    private var elementPrototype: Value = .undefined
    private var htmlPrototypes: [String: Value] = [:]
    private var elementProperty: ((Int64, String) -> String?)?
    private var writeElementID: ((Int64, String) -> Void)?
    private var lookupMarkup: ((Int64, String) -> [String]?)?
    private struct MarkupHandler {
        let source: String, parameter: String, origin: String, function: Value
    }
    private var markup: [Int64: [String: MarkupHandler]] = [:]
    // WebKit supplies the event-handler properties of the window, document and
    // element interfaces. Other on-prefixed names remain ordinary properties.
    private var report: ((String) -> Void)?

    private var backgroundDispatch: Value = .undefined
    private var bidiAutomationHelper: Value = .undefined
    private var automationSession: (identifier: String, helper: Value)?
    private var createDOMException: Value = .undefined
    @objc public private(set) var lastClassicScriptHadParseError = false

    @objc(initForWorkerWithTerminationCheck:)
    public init(terminationCheck: @escaping () -> Bool) {
        super.init()
        realm.browser = self
        realm.browserTerminationRequested = terminationCheck
        realm.shellCanBlock = false
        realm.allowsStringCompilation = false
        targets[0] = .object(realm.global)
        identifiers[realm.global] = (0, 0, nil)
    }

    @objc(configureConsole:)
    public func configureConsole(_ emit: @escaping (String, String, [WebKitConsoleFrame], Bool) -> Void) {
        let prototype = realm.allocate(HeapObject(prototype: realm.prototypes["Object"]))
        var console = HeapObject(prototype: realm.objectID(prototype))
        let tag = PropertyKey.symbol(.wellKnown("toStringTag"))
        console.set(tag, .string(Units("console".utf16)))
        console.nonEnumerable.insert(tag)
        console.readOnly.insert(tag)
        let logs = ["log", "info", "warn", "error", "debug"]
        for name in logs + ["trace", "assert", "group", "groupCollapsed", "groupEnd", "clear"] {
            let method = realm.nativeClosure(length: 0, name: name, capturedValues: []) { realm, _, arguments in
                if name == "assert", arguments.first?.booleanValue(in: realm) == true { return .undefined }
                if arguments.isEmpty && logs.contains(name) { return .undefined }
                let stack = realm.inspectorStack(limit: 200) // WebKit's ScriptCallStack.maxCallStackSizeToCapture.
                var text = ""
                if name != "clear" && name != "groupEnd" {
                    let values = name == "assert" ? arguments.dropFirst() : arguments[...]
                    text = try realm.withCallbackFrame(hostRoots: arguments) {
                        var units = Units()
                        for (index, value) in values.enumerated() {
                            let part: Units
                            if let id = realm.objectID(value), realm.heap[id].proxy != nil {
                                part = Units("[object Proxy]".utf16)
                            } else if case .symbol(let symbol) = value {
                                part = symbol.descriptiveString
                            } else {
                                do { part = try realm.textValue(value) }
                                catch is GuestThrow { part = [] }
                                catch Problem.js { part = [] }
                            }
                            if index > 0 && units.count < realm.stringUnitLimit { units.append(32) }
                            units.append(contentsOf: part.prefix(realm.stringUnitLimit - units.count))
                        }
                        return String(decoding: units, as: UTF16.self)
                    }
                }
                emit(name, text, stack.sites.map(WebKitConsoleFrame.init), stack.truncated)
                return .undefined
            }
            console.set(Units(name.utf16), method)
        }
        let value = realm.allocate(console)
        realm.heap[realm.global].hidden("console", value)
    }

    // The bindings are compiled into WebCore. Only data and operation names cross
    // this callback. Sources fetched on behalf of a page enter through evaluate.
    @objc(installBackgroundBindings:invoke:)
    public func installBackgroundBindings(_ body: String, invoke: @escaping (String, String) -> String) -> String? {
        do {
            let bootstrap = try realm.browserHandler(body, parameter: "native", origin: "webkit:background-bindings", scopeObjects: [], nestingLimit: 40)
            let call = realm.nativeClosure(length: 2, capturedValues: []) { realm, _, args in
                guard args.count == 2, case .string(let op) = args[0], case .string(let payload) = args[1] else {
                    throw Problem.js("TypeError")
                }
                let operation = String(decoding: op, as: UTF16.self)
                let text = String(decoding: payload, as: UTF16.self)
                let result = operation == "importScripts"
                    ? try realm.invokeImportedScripts { invoke(operation, text) } : invoke(operation, text)
                return .string(Units(result.utf16))
            }
            // Binary payloads stay out of JSON number arrays. These closures are
            // private to the binding factory and obey the realm's buffer limits.
            let encode = realm.nativeClosure(length: 1, capturedValues: []) { realm, _, args in
                guard let value = args.first, let id = realm.objectID(value) else { throw Problem.js("TypeError") }
                let bytes: Data
                if let view = realm.heap[id].view, let count = view.byteCount {
                    bytes = Data(try view.store.bytes(in: view.offset..<(view.offset + count)))
                } else if let buffer = realm.heap[id].byteStore, !buffer.detached {
                    bytes = Data(try buffer.bytes(in: 0..<buffer.count))
                } else {
                    throw Problem.js("TypeError")
                }
                return .string(Units(bytes.base64EncodedString().utf16))
            }
            let decode = realm.nativeClosure(length: 1, capturedValues: []) { realm, _, args in
                guard case .string(let units)? = args.first,
                      units.count <= ((realm.maximumBufferBytes + 2) / 3) * 4,
                      let data = Data(base64Encoded: String(decoding: units, as: UTF16.self)) else { throw Problem.js("TypeError") }
                let id = try realm.newBuffer(data.count)
                try realm.heap[id].byteStore?.replace(0..<data.count, with: Array(data))
                return .object(id)
            }
            // The serialized bytes already belong to the message when WebCore
            // accepts it. Detaching afterwards must not allocate another buffer.
            let finishTransfer = realm.nativeClosure(length: 2, capturedValues: []) { realm, _, args in
                guard args.count == 2, let id = realm.objectID(args[0]),
                      let buffer = realm.heap[id].byteStore, !buffer.shared, !buffer.detached, !buffer.wasmOwned else {
                    throw Problem.js("TypeError")
                }
                if case .bool(true) = args[1] { realm.detachBuffer(buffer) }
                return .undefined
            }
            if let id = realm.objectID(call) {
                realm.heap[id].hidden("encodeBuffer", encode)
                realm.heap[id].hidden("decodeBuffer", decode)
                realm.heap[id].hidden("finishTransfer", finishTransfer)
            }
            realm.beginBrowserCallback()
            backgroundDispatch = try realm.invokeCallback(bootstrap, receiver: .object(realm.global), arguments: [call])
            if realm.isCallable(backgroundDispatch) {
                createDOMException = try realm.property(backgroundDispatch, Units("createDOMException".utf16))
            }
            return nil
        } catch { return diagnostic(error) }
    }

    private func diagnostic(_ error: any Error) -> String {
        if let thrown = error as? GuestThrow, let text = try? realm.textValue(thrown.value) {
            return String(decoding: text.prefix(4096), as: UTF16.self)
        }
        return String(describing: error)
    }

    /// Run WebKit's WebDriver BiDi evaluator in the inspected document's global realm.
    /// WebKit supplies the helper from its build. The expression is a separate guest value.
    @objc(evaluateWebDriverBiDiWithHelper:expression:awaitPromise:maxDepth:timeout:completion:)
    public func evaluateWebDriverBiDi(helper source: String, expression: NSString, awaitPromise: Bool,
                                      maxDepth: Int32, timeout: Double,
                                      completion: @escaping (String, String?) -> Void) {
        runAutomationCommand(timeout: timeout, completion: completion) {
            if self.bidiAutomationHelper.same(.undefined) {
                let make = try self.automationFactory(source)
                self.bidiAutomationHelper = try self.realm.invokeCallback(make, receiver: .undefined, arguments: [], hostTask: true)
            }
            return (self.bidiAutomationHelper, "evaluateBidiScript", [
                .string(webKitCodeUnits(expression)), .bool(awaitPromise), .number(Double(maxDepth))
            ])
        }
    }

    private func automationFactory(_ source: String) throws -> Value {
        let bootstrap = try realm.browserHandler("return (\n" + source + "\n)", parameter: "unused",
            origin: "webkit:WebAutomationSessionProxy", scopeObjects: [], nestingLimit: 40)
        return try realm.invokeCallback(bootstrap, receiver: .undefined, arguments: [], hostTask: true)
    }

    @objc(evaluateWebDriverFunctionWithHelper:session:source:arguments:implicitCallback:forceGesture:timeout:validHandle:completion:)
    public func evaluateWebDriverFunction(helper source: String, session: String, function: NSString, arguments: [NSString],
                                          implicitCallback: Bool, forceGesture: Bool, timeout: Double,
                                          validHandle: @escaping (String) -> Bool, completion: @escaping (String, String?) -> Void) {
        runAutomationCommand(timeout: timeout, completion: completion) {
            if self.automationSession?.identifier != session {
                let factory = try self.automationFactory(source)
                let evaluate = self.realm.nativeClosure(length: 1, capturedValues: []) { realm, _, args in
                    guard case .string(let source)? = args.first else { throw Problem.js("TypeError") }
                    return try realm.evaluateWebDriverFunction(source)
                }
                let uuid = self.realm.nativeClosure(length: 0, capturedValues: []) { _, _, _ in
                    .string(Units(UUID().uuidString.utf16))
                }
                let valid = self.realm.nativeClosure(length: 1, capturedValues: []) { _, _, args in
                    guard case .string(let handle)? = args.first else { return .bool(false) }
                    return .bool(validHandle(String(decoding: handle, as: UTF16.self)))
                }
                let helper = try self.realm.invokeCallback(factory, receiver: .undefined,
                    arguments: [.string(Units(session.utf16)), evaluate, uuid, valid], hostTask: true)
                self.automationSession = (session, helper)
            }
            guard let helper = self.automationSession?.helper else { throw Problem.js("TypeError") }
            return (helper, "evaluateJavaScriptFunction", [
                .string(webKitCodeUnits(function)), self.realm.makeArray(arguments.map { .string(webKitCodeUnits($0)) }),
                .bool(implicitCallback), .bool(forceGesture)
            ])
        }
    }

    @objc(elementForWebDriverHandle:session:)
    public func elementForWebDriverHandle(_ handle: String, session: String) -> Int64 {
        guard let active = automationSession, active.identifier == session else { return 0 }
        depth += 1
        defer { depth -= 1 }
        do {
            if depth == 1 { realm.beginBrowserCallback() }
            let lookup = try realm.property(active.helper, Units("nodeForIdentifier".utf16))
            let value = try realm.invokeCallback(lookup, receiver: active.helper,
                arguments: [.string(Units(handle.utf16))], hostTask: true)
            guard let object = realm.objectID(value), let node = identifiers[object], node.nodeType == 1 else { return 0 }
            return node.key
        } catch { return 0 }
    }

    private func runAutomationCommand(timeout: Double, completion: @escaping (String, String?) -> Void,
                                      prepare: () throws -> (Value, String, [Value])) {
        depth += 1
        defer { depth -= 1 }
        var settled = false
        func finish(_ text: String, _ error: String?) {
            guard !settled else { return }
            settled = true
            completion(text, error)
        }
        do {
            if depth == 1 { realm.beginBrowserCallback() }
            let (helper, method, input) = try prepare()
            try realm.withCallbackFrame(hostRoots: [helper] + input) {
                let function = try realm.property(helper, Units(method.utf16))
                let receive = realm.nativeClosure(length: 3, capturedValues: []) { realm, _, args in
                    guard let result = args.dropFirst(2).first else { throw Problem.js("TypeError") }
                    if case .string(let text) = result {
                        finish(String(decoding: text, as: UTF16.self), nil)
                    } else if realm.objectID(result) != nil {
                        do {
                            let name = try realm.textValue(realm.property(result, Units("name".utf16)))
                            let message = try realm.textValue(realm.property(result, Units("message".utf16)))
                            finish(String(decoding: message, as: UTF16.self), String(decoding: name, as: UTF16.self))
                        } catch { finish(String(describing: error), "InternalError") }
                    } else {
                        finish("", "InternalError")
                    }
                    return .undefined
                }
                // The native caller binds the frame and request to the reply closure.
                let args = input + [.undefined, .undefined, receive, .number(timeout)]
                _ = try realm.invokeCallback(function, receiver: helper, arguments: args, hostTask: true)
            }
            if depth == 1 { try realm.drainJobs() }
        } catch { finish(diagnostic(error), "InternalError") }
    }

    @objc(dispatchBackground:payload:)
    public func dispatchBackground(_ operation: String, payload: String) -> String? {
        guard realm.isCallable(backgroundDispatch), realm.browserTerminationRequested?() != true else { return nil }
        if depth == 0 { realm.beginBrowserCallback() }
        depth += 1
        defer { depth -= 1 }
        do {
            let reply = try realm.invokeCallback(backgroundDispatch, receiver: .undefined, arguments: [
                .string(Units(operation.utf16)), .string(Units(payload.utf16))
            ])
            if depth == 1 { try realm.drainJobs() }
            guard case .string(let text) = reply else { return nil }
            return String(decoding: text, as: UTF16.self)
        } catch { report?(diagnostic(error)); return nil }
    }

    @objc(initWithReadTitle:writeTitle:)
    public init(readTitle: @escaping () -> String, writeTitle: @escaping (String) -> Void) {
        super.init()
        realm.browser = self
        realm.shellCanBlock = false
        // Deny string compilation until WebCore installs the document policy callback.
        realm.allowsStringCompilation = false

        realm.documentTitle = (readTitle, writeTitle)
        nodePrototype = realm.allocate(HeapObject(prototype: realm.prototypes["Object"]))
        characterDataPrototype = realm.allocate(HeapObject(prototype: realm.objectID(nodePrototype)))
        documentTypePrototype = realm.allocate(HeapObject(prototype: realm.objectID(nodePrototype)))
        fragmentPrototype = realm.allocate(HeapObject(prototype: realm.objectID(nodePrototype)))
        documentPrototype = realm.allocate(HeapObject(prototype: realm.objectID(nodePrototype)))
        var document = HeapObject(prototype: realm.objectID(documentPrototype))
        let title = Units("title".utf16)
        document.set(title, .undefined)
        document.accessors[title] = Accessor(getter: realm.builtin("Document.get title"), setter: realm.builtin("Document.set title"))
        let documentValue = realm.allocate(document)
        targets[0] = .object(realm.global)
        targets[-1] = documentValue
        identifiers[realm.global] = (0, 0, nil)
        if let id = realm.objectID(documentValue) { identifiers[id] = (-1, 9, nil) }
        elementPrototype = realm.allocate(HeapObject(prototype: realm.objectID(nodePrototype)))
        if let proto = realm.objectID(elementPrototype) { realm.heap[proto].hidden("click", realm.builtin("Web.click")) }
        for object in [Value.object(realm.global), nodePrototype] { installTargetMethods(object) }
        if let id = realm.objectID(documentPrototype) { realm.heap[id].hidden("getElementById", realm.builtin("Web.getElementById")) }
        realm.heap[realm.global].hidden("document", documentValue)
        for alias in ["window", "self"] {
            realm.heap[realm.global].hidden(alias, .object(realm.global))
        }
        for name in ["document", "window"] {
            let key = PropertyKey.string(Units(name.utf16))
            realm.heap[realm.global].readOnly.insert(key)
            realm.heap[realm.global].permanent.insert(key)
        }
    }

    @objc(enqueueWebCoreMicrotask:)
    public func enqueueWebCoreMicrotask(_ task: @escaping () -> Void) -> Bool {
        realm.enqueueJob { _ in task() }
        guard depth == 0, !webCoreCheckpointScheduled else { return false }
        webCoreCheckpointScheduled = true
        return true
    }

    @objc public func performWebCoreMicrotaskCheckpoint() {
        webCoreCheckpointScheduled = false
        guard depth == 0, realm.jobCursor < realm.jobs.count else { return }
        depth += 1
        defer { depth -= 1 }
        realm.beginBrowserCallback()
        do { try realm.drainJobs() } catch { report?(String(describing: error)) }
    }

    /// Returns a console diagnostic for WebCore. Script completion values are discarded.
    @objc(evaluateClassicScript:sourceURL:)
    public func evaluateClassicScript(_ source: String, sourceURL: String) -> String? {
        evaluate(source, origin: sourceURL, module: false)
    }

    private func evaluate(_ source: String, origin: String, module: Bool, completion: ((String) -> Void)? = nil) -> String? {
        depth += 1
        var parseError = false
        defer {
            depth -= 1
            if !module { lastClassicScriptHadParseError = parseError }
        }
        do {
            func run() throws -> ScriptResult {
                try realm.runScript(source, origin: origin, module: module, sourceName: responseURLs[origin], stringCompletion: completion,
                                    onClassicParseError: { parseError = true })
            }
            let result = depth == 1 ? try run() : try realm.withCallbackFrame(run)
            let diagnostic = result.name ?? result.detail ?? result.kind
            let message = realm.lastExceptionMessage.map { diagnostic + ": " + $0 } ?? diagnostic
            if depth == 1 { try realm.drainJobs() }
            return result.kind == "return" ? nil : message
        } catch { return String(describing: error) }
    }

    @objc(configureMessageHandlersWithAccess:legacy:post:)
    public func configureMessageHandlers(access: @escaping () -> Bool, legacy: Bool,
                                         post: @escaping (UInt64, Bool, NSArray, @escaping (NSArray?, String?, Bool) -> Void) -> Void) {
        messageHandlers = WebKitMessageHandlers(realm: realm, permitsAccess: access, legacy: legacy) { [weak self] registration, sync, value in
            guard let self, let handlers = self.messageHandlers else { throw Problem.js("TypeError") }
            let graph = WebKitResultGraph(self.realm)
            graph.root = value
            self.applicationResults.append(graph)
            defer { self.applicationResults.removeLast() }
            let records = try graph.records(isDOMObject: { self.identifiers[$0] != nil })
            let pending = sync ? nil : self.realm.objectID(self.realm.newPromise())
            if let pending { handlers.track(pending) }
            var immediate: Result<Value, Error> = .success(.undefined)
            let reply: WebKitMessageHandlers.Reply = { [weak self] rows, error, denied in
                guard let self else { return }
                if let pending, self.messageHandlers?.contains(pending) != true { return }
                defer { if let pending { self.messageHandlers?.finish(pending) } }
                let outer = self.depth == 0
                self.depth += 1
                defer { self.depth -= 1 }
                if outer { self.realm.beginBrowserCallback() }
                do {
                    let outcome = try self.realm.captureGuestError {
                        if denied {
                            let exception = try self.realm.invokeCallback(self.createDOMException, receiver: .undefined,
                                arguments: [.string(Units((error ?? "").utf16)), .string(Units("InvalidAccessError".utf16))])
                            throw GuestThrow(value: exception)
                        }
                        if let error { throw GuestThrow(value: self.realm.newError("Error", detail: error)) }
                        guard let rows else { return .undefined }
                        return try WebKitResultGraph.argument(rows, in: self.realm) { key, type, owner in
                            self.nodeOwners[key] = owner
                            return self.target(key, nodeType: type)
                        }
                    }
                    if let pending {
                        if outcome.rejected { self.realm.settle(pending, outcome) }
                        else { try self.realm.resolvePromise(pending, outcome.value) }
                    } else {
                        immediate = outcome.rejected ? .failure(GuestThrow(value: outcome.value)) : .success(outcome.value)
                    }
                    if outer { try self.realm.drainJobs() }
                } catch {
                    if let pending { self.realm.settle(pending, PromiseOutcome(value: self.realm.newError("Error", detail: String(describing: error)), rejected: true)) }
                    else { immediate = .failure(error) }
                }
            }
            if let records {
                post(registration, sync, records, reply)
            } else {
                reply(nil, "Unable to serialize the script message.", false)
            }
            if let pending { return .object(pending) }
            return try immediate.get()
        }
    }

    @objc(updateMessageHandlers:exposed:)
    public func updateMessageHandlers(_ entries: NSArray, exposed: Bool) {
        messageHandlers?.update(entries, exposed: exposed)
    }

    /// WKWebView evaluations share global lexical bindings with scripts in the page.
    @objc(evaluateForApplication:sourceURL:wantsResult:completion:)
    public func evaluateForApplication(_ source: String, sourceURL: String, wantsResult: Bool,
                                       completion: (NSArray?, String?) -> Void) {
        depth += 1
        defer { depth -= 1 }
        let graph = WebKitResultGraph(realm)
        applicationResults.append(graph)
        defer { applicationResults.removeLast() }
        do {
            func run() throws -> ScriptResult {
                try realm.runScriptWithCompletion(source, origin: sourceURL) { value in
                    if wantsResult { graph.root = value }
                }
            }
            let result = depth == 1 ? try run() : try realm.withCallbackFrame(run)
            let diagnostic = result.name ?? result.detail ?? result.kind
            let error = result.kind == "return" ? nil : realm.lastExceptionMessage.map { result.name == nil ? $0 : diagnostic + ": " + $0 } ?? diagnostic
            if depth == 1 { try realm.drainJobs() }
            let records = wantsResult && error == nil ? try graph.records { self.identifiers[$0] != nil } : nil
            completion(records, error)
        } catch { completion(nil, String(describing: error)) }
    }

    private final class ApplicationReply {
        var callback: ((NSArray?, String?) -> Void)?
        init(_ callback: @escaping (NSArray?, String?) -> Void) { self.callback = callback }

        func finish(_ records: NSArray?, _ error: String?) {
            let send = callback
            callback = nil
            send?(records, error)
        }

        deinit { callback?(nil, "Completion handler for function call is no longer reachable") }
    }

    @objc(callAsyncForApplication:sourceURL:arguments:wantsResult:completion:)
    public func callAsyncForApplication(_ body: String, sourceURL: String, arguments: NSArray,
                                        wantsResult: Bool, completion: @escaping (NSArray?, String?) -> Void) {
        let reply = ApplicationReply(completion)
        depth += 1
        defer { depth -= 1 }
        do {
            if depth == 1 { realm.beginBrowserCallback() }
            var names: [String] = []
            var values: [Value] = []
            for case let entry as NSArray in arguments {
                guard entry.count == 2, let name = entry[0] as? String, let records = entry[1] as? NSArray else {
                    throw Problem.js("TypeError")
                }
                let value = try realm.withCallbackFrame(hostRoots: values) {
                    try WebKitResultGraph.argument(records, in: realm) { key, type, owner in
                        let object = self.target(key, nodeType: type)
                        self.nodeOwners[key] = owner
                        return object
                    }
                }
                names.append(name)
                values.append(value)
            }
            guard names.count == arguments.count else { throw Problem.js("TypeError") }
            let function = try realm.browserAsyncFunction(body, names: names, origin: sourceURL)
            let promise = try realm.invokeCallback(function, receiver: .object(realm.global), arguments: values)
            guard let id = realm.objectID(promise) else { throw InterpreterFault.invalidProgram }
            try realm.observe(id) { [weak self] realm, outcome in
                guard let self else { return }
                do {
                    if outcome.rejected {
                        reply.finish(nil, String(decoding: try realm.textValue(outcome.value), as: UTF16.self))
                    } else if wantsResult {
                        let graph = WebKitResultGraph(realm)
                        graph.root = outcome.value
                        self.applicationResults.append(graph)
                        defer { self.applicationResults.removeLast() }
                        reply.finish(try graph.records { self.identifiers[$0] != nil }, nil)
                    } else {
                        reply.finish(nil, nil)
                    }
                } catch { reply.finish(nil, self.diagnostic(error)) }
            }
            if depth == 1 { try realm.drainJobs() }
        } catch Problem.js(let name, _) { reply.finish(nil, name) }
        catch { reply.finish(nil, diagnostic(error)) }
    }

    @objc(registerImportMap:baseURL:parseURL:report:)
    public func registerNativeImportMap(_ source: NSString, baseURL: String, parseURL: (String, String?) -> String?, report: (String, Bool) -> Void) {
        if let parsed = BrowserImportMap.parse(webKitCodeUnits(source), base: baseURL, realm: realm, parse: parseURL, report: report) {
            importMap.merge(parsed, report: report)
        }
    }

    public func registerImportMap(_ source: String, baseURL: String, parseURL: (String, String?) -> String?, report: (String, Bool) -> Void) {
        registerNativeImportMap(source as NSString, baseURL: baseURL, parseURL: parseURL, report: report)
    }

    @objc(resolveImport:baseURL:remember:parseURL:)
    public func resolveNativeImport(_ specifier: NSString, baseURL: String, remember: Bool, parseURL: (String, String?) -> String?) -> String? {
        importMap.resolve(webKitCodeUnits(specifier), base: baseURL, remember: remember, parse: parseURL)
    }

    public func resolveImport(_ specifier: String, baseURL: String, remember: Bool, parseURL: (String, String?) -> String?) -> String? {
        importMap.resolve(Units(specifier.utf16), base: baseURL, remember: remember, parse: parseURL)
    }

    @objc(integrityForModuleURL:)
    public func integrityForModuleURL(_ url: String) -> String? { importMap.integrityForURL(url).map { String(decoding: $0, as: UTF16.self) } }

    @objc(configureResolver:report:canCompile:)
    public func configure(resolve: @escaping (String, String) -> String?, report: @escaping (String) -> Void,
                          canCompile: @escaping (String) -> Bool) {
        self.report = report
        realm.reportModuleRejection = report
        realm.browserCanCompile = canCompile
        realm.moduleResponseURL = { [weak self] url in self?.responseURLs[url] ?? url }
        realm.resolveModuleURL = { [weak self] specifier, origin in
            guard let url = resolve(specifier, self?.responseURLs[origin] ?? origin) else { throw Problem.js("TypeError") }
            return url
        }
        realm.readModuleSource = { [weak self] id in
            guard let text = self?.sources[id] else { throw Problem.js("TypeError") }
            return text
        }
        realm.fetchImportedModule = { [weak self] id, origin, complete in
            guard let self, let fetch = fetchers[origin] ?? fetchers[""] else { complete("TypeError"); return }
            fetch(id.url, id.kind == "json") { [weak self] errorName in
                complete(errorName)
                guard let self, depth == 0 else { return }
                depth += 1
                defer { depth -= 1 }
                realm.beginBrowserCallback()
                do { try realm.drainJobs() } catch { report(String(describing: error)) }
            }
        }
    }

    @objc(setFetcher:forOrigin:)
    public func setFetcher(_ fetch: @escaping (String, Bool, @escaping (Bool) -> Void) -> Void, forOrigin origin: String) {
        setModuleFetcher({ url, json, done in
            fetch(url, json) { done($0 ? nil : "TypeError") }
        }, forOrigin: origin)
    }

    @objc(setModuleFetcher:forOrigin:)
    public func setModuleFetcher(_ fetch: @escaping (String, Bool, @escaping (String?) -> Void) -> Void, forOrigin origin: String) {
        fetchers[origin] = fetch
    }

    @objc(recordModule:requestURL:responseURL:json:)
    public func recordModule(_ source: String, requestURL: String, responseURL: String, json: Bool) {
        let id = ModuleID(url: requestURL, kind: json ? "json" : "javascript")
        if sources[id] == nil { sources[id] = source }
        responseURLs[requestURL] = responseURL
    }

    /// WebCore returns a single policy-checked resource per request. Dependency
    /// discovery, import attributes, cycles and bytecode all belong to this realm.
    public typealias ResourceFetch = (String, Bool, @escaping (String?, String?) -> Void) -> Void

    @objc(prepareModuleGraph:origin:json:fetch:completion:)
    public func prepareNativeModuleGraph(_ inlineSource: String?, origin: String, json: Bool,
                                         fetch: @escaping ResourceFetch, completion: @escaping (String?, Bool, String?) -> Void) {
        let root = ModuleID(url: origin, kind: json ? "json" : "javascript")
        prepareModuleGraph(inlineSource, origin: origin, json: json, fetch: fetch) { [weak self] message, fetchFailed in
            let name = message.map { diagnostic in
                if fetchFailed { return "TypeError" }
                return self?.realm.browserModuleExceptions[root]?.name ?? (diagnostic == "SyntaxError" ? "SyntaxError" : "TypeError")
            }
            completion(message, fetchFailed, name)
        }
    }

    public func prepareModuleGraph(_ inlineSource: String?, origin: String, json: Bool,
                                   fetch: @escaping ResourceFetch, completion: @escaping (String?, Bool) -> Void) {
        let root = ModuleID(url: origin, kind: json ? "json" : "javascript")
        let graph = BrowserModuleGraph(root: root, load: { [weak self] id, done in
            guard let self else { done(nil, nil); return }
            prepareOneModule(id, inline: id == root ? inlineSource : nil, fetch: fetch) { [weak self] requests, error in
                if let self, error != nil, let exception = self.realm.browserModuleExceptions[id] {
                    self.realm.browserModuleExceptions[root] = exception
                }
                done(requests, error)
            }
        }, completion: completion)
        graph.advance()
    }

    private func prepareOneModule(_ id: ModuleID, inline: String?, fetch: @escaping ResourceFetch,
                                  completion: @escaping ([ModuleID]?, String?) -> Void) {
        if let requests = moduleRequests[id] { completion(requests, nil); return }
        if let failure = moduleFailures[id] {
            switch failure {
            case .fetch: completion(nil, nil)
            case .parse(let error): completion(nil, error)
            }
            return
        }
        if pendingModuleSources[id] != nil { pendingModuleSources[id]?.append(completion); return }
        guard moduleRequests.count + moduleFailures.count + pendingModuleSources.count < 4096 else {
            completion(nil, "Module graph size limit exceeded"); return
        }
        pendingModuleSources[id] = [completion]
        func finish(_ text: String?, _ response: String?) {
            guard let waiters = pendingModuleSources.removeValue(forKey: id) else { return }
            var requests: [ModuleID]?
            var error: String?
            if let text, let response {
                do {
                    responseURLs[id.url] = response
                    let parsed = try realm.compileModule(id, text)
                    let dependencies = try parsed.program.moduleInfo.requests.map { try realm.moduleID($0, from: id.url) }
                    sources[id] = text
                    realm.preparedBrowserModules[id] = parsed
                    moduleRequests[id] = dependencies
                    requests = dependencies
                } catch let Problem.js(name,_) {
                    error = name
                } catch let thrown as GuestThrow {
                    // Keep the guest exception for import() and the original diagnostic
                    // for script-element errors, including repeated loads.
                    if let idOfError = realm.objectID(thrown.value), let name = realm.heap[idOfError].errorClass {
                        realm.browserModuleExceptions[id] = (name, thrown.value)
                        if case .string(let message) = realm.heap[idOfError].values[Units("message".utf16)], !message.isEmpty {
                            error = name + ": " + String(decoding: message, as: UTF16.self)
                        } else { error = name }
                    } else { error = diagnostic(thrown) }
                } catch let failure { error = diagnostic(failure) }
            }
            if requests == nil { moduleFailures[id] = error.map(ModuleFailure.parse) ?? .fetch }
            for waiter in waiters { waiter(requests, error) }
        }
        if let inline { finish(inline, responseURLs[id.url] ?? id.url) }
        else { fetch(id.url, id.kind == "json", finish) }
    }

    @objc(newScriptOrigin:)
    public func newScriptOrigin(_ base: String) -> String {
        let key = "\u{0}script" + String(nextID)
        nextID += 1
        responseURLs[key] = base
        return key
    }

    @objc(evaluateModule:origin:)
    public func evaluateModule(_ inlineSource: String?, origin: String) -> String? {
        guard let source = inlineSource ?? sources[ModuleID(url: origin, kind: "javascript")] else {
            return "module source unavailable"
        }
        return evaluate(source, origin: origin, module: true)
    }

    @objc(evaluateNavigation:sourceURL:)
    public func evaluateNavigation(_ source: String, sourceURL: String) -> String? {
        var result: String?
        if let diagnostic = evaluate(source, origin: sourceURL, module: false, completion: { result = $0 }) {
            report?(diagnostic)
        }
        return result
    }

    @objc(configureElements:click:listen:)
    public func configureElements(find: @escaping (String) -> Int64, click: @escaping (Int64) -> Void,
                                  listen: @escaping (Int64, String, Int, Bool, Bool, Int, Bool) -> (() -> Void)?) {
        self.findElement = find
        self.clickElement = click
        self.listen = listen
    }

    @objc(configureTimers:cancel:)
    public func configureTimers(schedule: @escaping (Int32, Bool) -> Int32, cancel: @escaping (Int32) -> Void) {
        scheduleTimer = schedule
        cancelTimer = cancel
        for name in ["setTimeout", "clearTimeout", "setInterval", "clearInterval", "queueMicrotask"] {
            realm.heap[realm.global].hidden(name, realm.builtin("Web." + name))
        }
    }

    private func timerMethod(_ name: String, _ arguments: [Value]) throws -> Value {
        let callback = arguments.first ?? .undefined
        if name == "Web.queueMicrotask" {
            guard realm.isCallable(callback) else { throw Problem.js("TypeError") }
            realm.enqueueJob(roots: { $0.value(callback) }) { [weak self] realm in
                do { _ = try realm.invokeCallback(callback, receiver: .undefined, arguments: []) }
                catch { self?.report?(String(describing: error)) }
            }
            return .undefined
        }
        if name == "Web.clearTimeout" || name == "Web.clearInterval" {
            let id = Int32(bitPattern: uint32(try realm.numberValue(callback)))
            if timers.removeValue(forKey: id) != nil { cancelTimer?(id) }
            return .undefined
        }
        let delay = Int32(bitPattern: uint32(try realm.numberValue(arguments.count > 1 ? arguments[1] : .undefined)))
        let source = realm.isCallable(callback) ? nil : String(decoding: try realm.textValue(callback), as: UTF16.self)
        if let source, realm.browserCanCompile?(source) != true { return .number(0) }
        let repeating = name == "Web.setInterval"
        let id = scheduleTimer?(delay, repeating) ?? 0
        if id != 0 {
            timers[id] = TimerCallback(callback: callback, arguments: Array(arguments.dropFirst(2)),
                                       source: source, origin: realm.browserScriptOrigin ?? "", repeating: repeating)
        }
        return .number(Double(id))
    }

    @objc(fireTimer:)
    public func fireTimer(_ id: Int32) {
        guard let timer = timers[id] else { return }
        if !timer.repeating { timers.removeValue(forKey: id) }
        if let source = timer.source {
            if let error = evaluate(source, origin: timer.origin, module: false) { report?(error) }
            return
        }
        realm.beginBrowserCallback()
        depth += 1
        defer { depth -= 1 }
        do { _ = try realm.invokeCallback(timer.callback, receiver: .object(realm.global), arguments: timer.arguments) }
        catch { report?(String(describing: error)) }
        do { try realm.drainJobs() } catch { report?(String(describing: error)) }
    }

    private func installTargetMethods(_ target: Value) {
        guard let id = realm.objectID(target) else { return }
        for name in ["addEventListener", "removeEventListener"] {
            realm.heap[id].hidden(name, realm.builtin("Web." + name))
        }
    }

    @objc(configureProperties:writeID:markup:windowHandlers:documentHandlers:elementHandlers:)
    public func configureProperties(read: @escaping (Int64, String) -> String?,
                                    writeID: @escaping (Int64, String) -> Void,
                                    markup: @escaping (Int64, String) -> [String]?,
                                    windowHandlers: [String], documentHandlers: [String], elementHandlers: [String]) {
        elementProperty = read
        writeElementID = writeID
        lookupMarkup = markup
        if let doc = targets[-1] { installAttributes(doc, names: documentHandlers) }
        installAttributes(.object(realm.global), names: windowHandlers)
        installAttributes(elementPrototype, names: elementHandlers)
        if let id = realm.objectID(elementPrototype) {
            for name in ["id", "tagName"] {
                let key = Units(name.utf16)
                realm.heap[id].set(key, .undefined)
                realm.heap[id].accessors[key] = Accessor(getter: realm.builtin("Web.element." + name), setter: name == "id" ? realm.builtin("Web.setID") : .undefined)
            }
        }
    }

    private func installAttributes(_ target: Value, names: [String]) {
        guard let id = realm.objectID(target) else { return }
        for name in names {
            let key = Units(("on" + name).utf16)
            realm.heap[id].set(key, .null)
            realm.heap[id].accessors[key] = Accessor(getter: realm.builtin("Web.get." + name), setter: realm.builtin("Web.set." + name))
        }
    }

    private func installDOMInterface(_ name: String, prototype: Value) -> Value {
        let constructor = realm.nativeClosure(length: 0, name: name, capturedValues: []) { _, _, _ in
            throw Problem.js("TypeError")
        }
        if let c = realm.objectID(constructor) {
            let property = PropertyKey.string(Units("prototype".utf16))
            realm.heap[c].set(property, prototype)
            realm.heap[c].readOnly.insert(property)
            realm.heap[c].nonEnumerable.insert(property)
            realm.heap[c].permanent.insert(property)
        }
        realm.heap[realm.global].hidden(name, constructor)
        if let id = realm.objectID(prototype) {
            realm.heap[id].hidden("constructor", constructor)
            realm.setTag(id, name)
        }
        return constructor
    }

    public func installDOMNodeInterface(constants: [(String, UInt16)]) {
        let constructor = installDOMInterface("Node", prototype: nodePrototype)
        for target in [constructor, nodePrototype] {
            guard let id = realm.objectID(target) else { continue }
            for (name, value) in constants {
                let key = PropertyKey.string(Units(name.utf16))
                realm.heap[id].set(key, .number(Double(value)))
                realm.heap[id].readOnly.insert(key)
                realm.heap[id].permanent.insert(key)
            }
        }
    }

    public func installDOMNodeLists() {
        let prototype = realm.allocate(HeapObject(prototype: realm.prototypes["Object"]))
        guard let id = realm.objectID(prototype) else { return }
        nodeListPrototype = prototype
        _ = installDOMInterface("NodeList", prototype: prototype)
        let length = Units("length".utf16)
        let getter = realm.nativeClosure(length: 0, name: "get length", capturedValues: []) { realm, receiver, _ in
            guard let object = realm.objectID(receiver), let list = realm.heap[object].indexedHost else { throw Problem.js("TypeError") }
            return .number(Double(list.length()))
        }
        realm.heap[id].set(length, .undefined)
        realm.heap[id].accessors[length] = Accessor(getter: getter, setter: .undefined)
        let item = realm.nativeClosure(length: 1, name: "item", capturedValues: []) { realm, receiver, arguments in
            guard let object = realm.objectID(receiver), let list = realm.heap[object].indexedHost,
                  let first = arguments.first else { throw Problem.js("TypeError") }
            return list.item(try uint32(realm.numberValue(first))) ?? .null
        }
        realm.heap[id].set(Units("item".utf16), item)
        for method in ["entries", "keys", "values", "forEach"] {
            realm.heap[id].set(Units(method.utf16), realm.builtin("Array.prototype." + method))
        }
        let iterator = PropertyKey.symbol(.wellKnown("iterator"))
        realm.heap[id].set(iterator, realm.builtin("Array.prototype.values"))
        realm.heap[id].nonEnumerable.insert(iterator)
    }

    private func listNode(_ result: WebDOMResult) -> Value? {
        switch result {
        case .document: return target(-1)
        case .element(let key, let owner): return ownNode(key, type: 1, interface: nil, owner: owner)
        case .node(let key, let type, let owner): return ownNode(key, type: type, interface: nil, owner: owner)
        case .scriptElement(let key, let owner): return ownNode(key, type: 1, interface: "HTMLScriptElement", owner: owner)
        case .htmlElement(let key, let name, let owner): return ownNode(key, type: 1, interface: name, owner: owner)
        default: return nil
        }
    }

    private func ownNode(_ key: Int64, type: Int, interface: String?, owner: AnyObject) -> Value {
        let value = target(key, nodeType: type, htmlInterface: interface)
        nodeOwners[key] = owner
        return value
    }

    public func installDOMNodeLookup(_ lookup: @escaping (Int64) -> WebDOMResult) {
        lookupNode = lookup
    }

    private func htmlPrototype(_ name: String) -> Value {
        if let existing = htmlPrototypes[name] { return existing }
        let parent = name == "HTMLElement" ? elementPrototype : htmlPrototype("HTMLElement")
        let value = realm.allocate(HeapObject(prototype: realm.objectID(parent)))
        htmlPrototypes[name] = value
        return value
    }

    /// Install a Web IDL member on its interface prototype in this realm.
    public func installDOMMember(_ name: String, on surface: WebDOMInterface, kind: WebDOMMember,
                                 read: @escaping (Int64, [UInt16]) -> WebDOMResult) {
        bindDOMMember(name, on: surface, kind: kind) { receiver, arguments in read(receiver, arguments.text) }
    }

    public func bindDOMMember(_ name: String, on surface: WebDOMInterface, kind: WebDOMMember,
                              call: @escaping (Int64, WebDOMArguments) -> WebDOMResult) {
        let prototypes: [Value]
        switch surface {
        case .node: prototypes = [nodePrototype]
        case .document: prototypes = [documentPrototype]
        case .element: prototypes = [elementPrototype]
        case .scriptElement: prototypes = [htmlPrototype("HTMLScriptElement")]
        case .htmlElement(let name): prototypes = [htmlPrototype(name)]
        case .parentNode: prototypes = [documentPrototype, elementPrototype, fragmentPrototype]
        case .characterData: prototypes = [characterDataPrototype]
        case .documentType: prototypes = [documentTypePrototype]
        case .documentFragment: prototypes = [fragmentPrototype]
        case .nonDocumentTypeChildNode: prototypes = [elementPrototype, characterDataPrototype]
        }
        let setter = kind.isSetter
        let functionName = kind.isGetter ? "get " + name : setter ? "set " + name : name
        let function = realm.nativeClosure(length: kind.length, name: functionName, capturedValues: []) { [weak self] realm, receiver, args in
            guard let self, let id = realm.objectID(receiver), let target = identifiers[id],
                  surface.accepts(nodeType: target.nodeType, htmlInterface: target.htmlInterface) else { throw Problem.js("TypeError") }
            if !setter && args.count < kind.length { throw Problem.js("TypeError") }
            var arguments = WebDOMArguments()
            switch kind {
            case .rootNode:
                if let options = args.first, !options.same(.undefined), !options.same(.null) {
                    guard realm.objectID(options) != nil else { throw Problem.js("TypeError") }
                    arguments.boolean = try realm.property(options, Units("composed".utf16)).booleanValue(in: realm)
                }
            case .booleanSetter: arguments.boolean = (args.first ?? .undefined).booleanValue(in: realm)
            case .longSetter, .unsignedLongSetter:
                let bits = uint32(try realm.numberValue(args.first ?? .undefined))
                arguments.integer = kind == .longSetter ? Int64(Int32(bitPattern: bits)) : Int64(bits)
            case .scalarStringSetter:
                let text = try realm.textValue(args.first ?? .undefined)
                arguments.text = Array(String(decoding: text, as: UTF16.self).utf16)
            case .nullableTextSetter, .characterDataSetter, .stringSetter, .stringMethod, .createElement:
                let first = args.first ?? .undefined
                // WebCore's nodeValue and textContent setters both normalize a
                // null DOMString to empty. CharacterData.data only does so for null.
                switch (kind, first) {
                case (.nullableTextSetter, .null), (.nullableTextSetter, .undefined), (.characterDataSetter, .null): break
                default: arguments.text = Array(try realm.textValue(first))
                }
                if kind == .createElement, args.count > 1 {
                    let options = args[1]
                    if realm.objectID(options) != nil {
                        switch try realm.property(options, Units("customElementRegistry".utf16)) {
                        case .null: arguments.usesNullRegistry = true
                        case .undefined: break
                        default: throw Problem.js("TypeError")
                        }
                    } else if !options.same(.null) && !options.same(.undefined) {
                        _ = try realm.textValue(options)
                    }
                }
            case .nodeMethod, .nullableNodeMethod, .twoNodeMethod, .nodeAndNullableNodeMethod:
                arguments.firstNode = try self.nodeArgument(args[0], nullable: kind == .nullableNodeMethod)
                if kind.length == 2 {
                    arguments.secondNode = try self.nodeArgument(args[1], nullable: kind == .nodeAndNullableNodeMethod)
                }
            case .getter, .childNodesGetter, .method: break
            }
            if kind == .childNodesGetter, let existing = self.childLists[target.key] {
                let list = realm.objectValue(existing.id)
                if realm.heap[id].childNodeList == nil {
                    let pristine = self.originalWrappers[target.key]?.valid == true
                    realm.heap[id].childNodeList = list
                    if pristine { self.originalWrappers[target.key] = realm.heap.observe(id) }
                }
                return list
            }
            let result = call(target.key, arguments)
            switch result {
            case .invalidReceiver: throw Problem.js("TypeError")
            case .typeError(let message): throw GuestThrow(value: realm.newError("TypeError", message: Units(message)))
            case .exception(let name, let message):
                let error = try realm.invokeCallback(self.createDOMException, receiver: .undefined, arguments: [.string(Units(message)), .string(Units(name))])
                throw GuestThrow(value: error)
            case .null: return .null
            case .undefined: return .undefined
            case .argument(let index):
                guard args.indices.contains(index) else { throw Problem.js("TypeError") }
                return args[index]
            case .boolean(let value): return .bool(value)
            case .number(let value): return .number(Double(value))
            case .string(let units): return .string(Units(units))
            case .nodeList(let count, let item):
                let indices = HostIndexedProperties(length: count) { [weak self] index in self?.listNode(item(index)) }
                let list = realm.allocate(HeapObject(slots: .init(indexedHost: indices), prototype: realm.objectID(self.nodeListPrototype)))
                if kind == .childNodesGetter, let listID = realm.objectID(list) {
                    let pristine = self.originalWrappers[target.key]?.valid == true
                    realm.heap[id].childNodeList = list
                    if pristine { self.originalWrappers[target.key] = realm.heap.observe(id) }
                    self.childLists[target.key] = (listID, realm.heap.observe(listID))
                }
                return list
            case .document, .element, .node, .scriptElement, .htmlElement: return self.listNode(result) ?? .null
            }
        }
        let key = Units(name.utf16)
        for prototype in prototypes {
            guard let id = realm.objectID(prototype) else { continue }
            if setter {
                realm.heap[id].accessors[.string(key), default: Accessor()].setter = function
                continue
            }
            realm.heap[id].set(key, kind.isGetter ? .undefined : function)
            realm.heap[id].nonEnumerable.remove(.string(key))
            if kind.isGetter { realm.heap[id].accessors[key] = Accessor(getter: function, setter: .undefined) }
        }
    }

    private func nodeArgument(_ value: Value, nullable: Bool) throws -> Int64 {
        if nullable && (value.same(.null) || value.same(.undefined)) { return 0 }
        guard let id = realm.objectID(value), let target = identifiers[id], target.nodeType > 0 else { throw Problem.js("TypeError") }
        return target.key
    }

    private func target(_ key: Int64, nodeType: Int? = nil, htmlInterface: String? = nil) -> Value {
        if let existing = targets[key] { return existing }
        guard key > 0 else { return .null }
        var type = nodeType ?? 1
        var interface = htmlInterface
        if interface == nil && (nodeType == nil || nodeType == 1), let lookupNode {
            switch lookupNode(key) {
            case .node(_, let nativeType, let owner):
                type = nativeType
                nodeOwners[key] = owner
            case .htmlElement(_, let name, let owner):
                interface = name
                nodeOwners[key] = owner
            case .scriptElement(_, let owner):
                interface = "HTMLScriptElement"
                nodeOwners[key] = owner
            default: return .null
            }
        }
        let prototype: Value
        switch type {
        case 1: prototype = interface.map(htmlPrototype) ?? elementPrototype
        case 3, 4, 7, 8: prototype = characterDataPrototype
        case 9: prototype = documentPrototype
        case 10: prototype = documentTypePrototype
        case 11: prototype = fragmentPrototype
        default: prototype = nodePrototype
        }
        let value = realm.allocate(HeapObject(prototype: realm.objectID(prototype)))
        if let id = realm.objectID(value) {
            identifiers[id] = (key, type, interface)
            originalWrappers[key] = realm.heap.observe(id)
        }
        targets[key] = value
        return value
    }

    func traceRoots(_ trace: HeapTrace) {
        messageHandlers?.trace(trace)
        for result in applicationResults { result.traceRoots(trace) }
        trace.value(backgroundDispatch)
        trace.value(bidiAutomationHelper)
        if let session = automationSession { trace.value(session.helper) }
        trace.value(createDOMException)
        trace.value(nodePrototype)
        trace.value(characterDataPrototype)
        trace.value(documentTypePrototype)
        trace.value(fragmentPrototype)
        trace.value(documentPrototype)
        trace.value(nodeListPrototype)
        for (key, list) in childLists where !list.original.valid {
            trace.object(list.id)
            if let wrapper = targets[key] { trace.value(wrapper) }
        }
        trace.value(elementPrototype)
        htmlPrototypes.values.forEach(trace.value)
        for handlers in markup.values { handlers.values.forEach { trace.value($0.function) } }
        for (key, wrapper) in targets where key <= 0 || originalWrappers[key]?.valid != true {
            trace.value(wrapper)
        }
        for listener in listeners.values {
            if let target = targets[listener.target] { trace.value(target) }
        }
        listeners.values.forEach { trace.value($0.callback) }
        for timer in timers.values {
            trace.value(timer.callback)
            timer.arguments.forEach(trace.value)
        }
        activeEvents.keys.forEach { trace.object($0) }
    }

    func releaseUnreachableWrappers(_ live: Set<Int>) {
        messageHandlers?.swept(live)
        childLists = childLists.filter { live.contains($0.value.id) }
        for (id, target) in identifiers where target.key > 0 && !live.contains(id) {
            let key = target.key
            targets.removeValue(forKey: key)
            identifiers.removeValue(forKey: id)
            originalWrappers.removeValue(forKey: key)
            nodeOwners.removeValue(forKey: key)
        }
    }

    func call(_ name: String, receiver: Value, arguments: [Value]) throws -> Value {
        let first = arguments.first ?? .undefined
        if name.hasPrefix("Web.event.") {
            guard let id = realm.objectID(receiver) else { throw Problem.js("TypeError") }
            let operation = String(name.dropFirst("Web.event.".count))
            if let action = activeEvents[id] {
                let canceled = action(operation)
                realm.heap[id].set(Units("defaultPrevented".utf16), .bool(canceled))
            }
            return .undefined
        }
        let key: Int64
        if receiver.same(.undefined) { key = 0 }
        else if let id = realm.objectID(receiver), let target = identifiers[id] { key = target.key }
        else { throw Problem.js("TypeError") }
        if ["Web.setTimeout", "Web.clearTimeout", "Web.setInterval", "Web.clearInterval", "Web.queueMicrotask"].contains(name) {
            guard key == 0 else { throw Problem.js("TypeError") }
            return try timerMethod(name, arguments)
        }
        if name == "Web.setID" {
            guard key > 0 else { throw Problem.js("TypeError") }
            writeElementID?(key, String(decoding: try realm.textValue(first), as: UTF16.self))
            return .undefined
        }
        if name.hasPrefix("Web.element.") {
            guard key > 0 else { throw Problem.js("TypeError") }
            return .string(Units((elementProperty?(key, String(name.dropFirst(12))) ?? "").utf16))
        }
        if name == "Web.click" {
            guard key > 0 else { throw Problem.js("TypeError") }
            clickElement?(key)
            return .undefined
        }
        if name == "Web.getElementById" {
            guard key == -1 else { throw Problem.js("TypeError") }
            return target(findElement?(String(decoding: try realm.textValue(first), as: UTF16.self)) ?? -2)
        }
        let attribute = name.hasPrefix("Web.get.") || name.hasPrefix("Web.set.")
        let type = attribute ? String(name.dropFirst(8)) : String(decoding: try realm.textValue(first), as: UTF16.self)
        let callback = attribute ? first : (arguments.count > 1 ? arguments[1] : .undefined)
        let options = arguments.count > 2 ? arguments[2] : .undefined
        let dictionary = realm.objectID(options) != nil
        let capture = dictionary ? try realm.property(options, Units("capture".utf16)).booleanValue(in:realm) : options.booleanValue(in:realm)
        let existing = listeners.first { _, listener in
            listener.target == key && listener.type == type && listener.attribute == attribute
                && (attribute || listener.capture == capture && listener.callback.same(callback))
        }
        if name.hasPrefix("Web.get.") {
            if let existing { return existing.value.callback }
            guard let descriptor = lookupMarkup?(key, type), descriptor.count == 3 else { return .null }
            do { return try markupFunction(key, type: type, source: descriptor[0], parameter: descriptor[1], origin: descriptor[2]) }
            catch { report?(String(describing: error)); return .null }
        }
        if attribute { markup[key]?.removeValue(forKey: type) }
        if name == "Web.removeEventListener" || attribute && !realm.isCallable(callback) {
            if let existing { existing.value.remove(); listeners.removeValue(forKey: existing.key) }
            else if attribute { _ = listen?(key, type, 0, false, false, -1, true) }
            return .undefined
        }
        if !attribute && (callback.same(.null) || callback.same(.undefined)) { return .undefined }
        guard realm.isCallable(callback) || realm.objectID(callback) != nil else { throw Problem.js("TypeError") }
        if let existing, !attribute || existing.value.callback.same(callback) { return .undefined }
        let once = dictionary ? try realm.property(options, Units("once".utf16)).booleanValue(in:realm) : false
        let passive = dictionary ? try realm.property(options, Units("passive".utf16)) : .undefined
        let token = nextID
        nextID += 1
        if let remove = listen?(key, type, token, capture, once, passive.same(.undefined) ? -1 : (passive.booleanValue(in:realm) ? 1 : 0), attribute) {
            if let existing { listeners.removeValue(forKey: existing.key) }
            listeners[token] = Listener(target: key, type: type, callback: callback, capture: capture,
                                        once: once, attribute: attribute, remove: remove)
        }
        return .undefined
    }

    private func markupFunction(_ key: Int64, type: String, source: String, parameter: String, origin: String) throws -> Value {
        if let cached = markup[key]?[type], cached.source == source && cached.parameter == parameter && cached.origin == origin {
            return cached.function
        }
        let scope = key > 0 && parameter == "event" ? [targets[-1] ?? .null, target(key)] : []
        let function = try realm.browserHandler(source, parameter: parameter, origin: origin, scopeObjects: scope)
        markup[key, default: [:]][type] = MarkupHandler(source: source, parameter: parameter, origin: origin, function: function)
        return function
    }

    @objc(dispatch:source:parameter:origin:type:target:currentTarget:bubbles:cancelable:defaultPrevented:action:)
    public func dispatch(_ token: Int, source: String?, parameter: String, origin: String, type: String,
                         target targetID: Int64, currentTarget: Int64, bubbles: Bool, cancelable: Bool,
                         defaultPrevented: Bool, action: @escaping (String) -> Bool) -> String? {
        if depth == 0 { realm.beginBrowserCallback() }
        depth += 1
        defer {
            if depth == 1 {
                do { try realm.drainJobs() } catch { report?(String(describing: error)) }
            }
            depth -= 1
        }
        do {
            var receiver = target(currentTarget)
            let handler: Value
            if let source { handler = try markupFunction(currentTarget, type: type, source: source, parameter: parameter, origin: origin) }
            else if let listener = listeners[token] {
                if listener.once { listeners.removeValue(forKey: token) }
                if realm.isCallable(listener.callback) { handler = listener.callback }
                else {
                    receiver = listener.callback
                    handler = try realm.property(receiver, Units("handleEvent".utf16))
                }
            } else { return nil }
            var event = HeapObject(prototype: realm.prototypes["Object"])
            for (key, value) in [("type", Value.string(Units(type.utf16))), ("target", target(targetID)),
                                 ("currentTarget", target(currentTarget)), ("bubbles", .bool(bubbles)),
                                 ("cancelable", .bool(cancelable)), ("defaultPrevented", .bool(defaultPrevented))] {
                event.set(Units(key.utf16), value)
            }
            for method in ["preventDefault", "stopPropagation", "stopImmediatePropagation"] {
                event.hidden(method, realm.builtin("Web.event." + method))
            }
            let argument = realm.allocate(event)
            guard let id = realm.objectID(argument) else { return nil }
            activeEvents[id] = action
            defer {
                activeEvents.removeValue(forKey: id)
                realm.heap[id].set(Units("currentTarget".utf16), .null)
            }
            let value = try realm.invokeCallback(handler, receiver: receiver, arguments: [argument])
            if type == "beforeunload", !value.same(.null), !value.same(.undefined) {
                return String(decoding: try realm.textValue(value), as: UTF16.self)
            }
            return value.same(.bool(false)) ? "" : nil
        } catch { report?(String(describing: error)); return nil }
    }
}

// Separate traversal state lets concurrent roots share individual fetches without
// waiting on each other's graph (including when those roots form a cycle).
private final class BrowserModuleGraph {
    private let load: (ModuleID, @escaping ([ModuleID]?, String?) -> Void) -> Void
    private var completion: ((String?, Bool) -> Void)?
    private var queue: [ModuleID]
    private var seen: Set<ModuleID>
    private var cursor = 0
    private var advancing = false
    private var waiting = false

    init(root: ModuleID, load: @escaping (ModuleID, @escaping ([ModuleID]?, String?) -> Void) -> Void,
         completion: @escaping (String?, Bool) -> Void) {
        queue = [root]
        seen = [root]
        self.load = load
        self.completion = completion
    }

    func advance() {
        guard !advancing else { return }
        advancing = true
        defer { advancing = false }
        while !waiting, let complete = completion {
            guard cursor < queue.count else { completion = nil; complete(nil, false); return }
            let id = queue[cursor]
            cursor += 1
            waiting = true
            load(id) { requests, parseError in
                self.waiting = false
                guard let requests else {
                    self.completion = nil
                    complete(parseError ?? "Unable to fetch module " + id.url, parseError == nil)
                    return
                }
                for dep in requests where self.seen.insert(dep).inserted {
                    guard self.seen.count <= 4096 else {
                        self.completion = nil
                        complete("Module graph size limit exceeded", false)
                        return
                    }
                    self.queue.append(dep)
                }
                self.advance()
            }
        }
    }
}
#endif

import Foundation
import Interpreter

// Shell protocol used by the upstream WebKit test drivers.
// Preserve script boundaries and refuse unsupported modes instead of emulating them.
func fail(_ reason: String) -> Never {
    print("Exception: SwiftHarness: \(reason)")
    exit(2)
}

struct Input {
    let contents: String
    let strict: Bool
    let inline: Bool
    let module: Bool
}

enum ShellFileError: Error { case limit, encoding, specifier, open }

func readData(_ url: URL, limit: Int = maximumShellScriptBytes) throws -> Data {
    let file: FileHandle
    do { file = try FileHandle(forReadingFrom:url) }
    catch { throw ShellFileError.open }
    defer { try? file.close() }
    var data = Data()
    while data.count <= limit {
        let size = min(65_536, limit + 1 - data.count)
        guard let chunk = try file.read(upToCount: size), !chunk.isEmpty else { break }
        data.append(chunk)
    }
    guard data.count <= limit else { throw ShellFileError.limit }
    return data
}

func readSource(_ url: URL) throws -> String {
    guard let text = try String(data: readData(url), encoding: .utf8) else { throw ShellFileError.encoding }
    return text
}

// These knobs control tiers, inlining and repatching which never run with the JIT disabled.
private func inactiveJITOption(_ argument: String) -> Bool {
    guard argument.hasPrefix("--"), let equals = argument.firstIndex(of:"=") else { return false }
    let name = argument[argument.index(argument.startIndex,offsetBy:2)..<equals]
    let value = argument[argument.index(after:equals)...]
    switch name {
    case "useBBQJIT","useOMGJIT","useOMGInlining","coalesceSpillSlots","useWasmOSR","useWasmFastMemory","useWasmFaultSignalHandler","forceEagerCompilation","useEagerCodeBlockJettisonTiming","useConcurrentJIT","testTheFTL","useDFGJIT","useFTLJIT","useHandlerICInFTL",
         "useArchitectureSpecificOptimizations","useAccessInlining","validateBCE","validateGraph",
         "validateGraphAtEachPhase","validateFTLOSRExitLiveness","validateAbstractInterpreterState","validateDFGClobberize",
         "useB3CanonicalizePrePostIncrements","useObjectAllocationSinking","poisonDeadOSRExitVariables",
         "forceUnlinkedDFG","usePolymorphicAccessInlining","airGreedyRegAllocSplitAroundLoops","forceGCSlowPaths","useRegExpJIT":
        return ["false","true","0","1"].contains(value)
    case "wasmInliningMaximumWasmCalleeSize","thresholdForBBQOptimizeAfterWarmUp","thresholdForBBQOptimizeSoon","thresholdForJITSoon","thresholdForJITAfterWarmUp","thresholdForOptimizeSoon",
         "thresholdForOptimizeAfterWarmUp","thresholdForOptimizeAfterLongWarmUp","thresholdForFTLOptimizeSoon",
         "thresholdForFTLOptimizeAfterWarmUp","thresholdForOMGOptimizeAfterWarmUp","thresholdForOMGOptimizeSoon","repatchBufferingCountdown",
         "maximumEvalCacheableSourceLength","maxPolymorphicAccessInliningListSize","osrExitCountForReoptimization",
         "maximumFunctionForCallInlineCandidateBytecodeCostForFTL","maximumFunctionForCallInlineCandidateBytecodeCostForDFG":
        return UInt32(value) != nil
    case "dfgAllowlist": return !value.isEmpty
    case "jitPolicyScale","validateAbstractInterpreterStateProbability":
        return Double(value).map { (0...1).contains($0) } ?? false
    default: return false
    }
}

func run(_ realm: JavaScriptRealm) throws {
    if let configured = ProcessInfo.processInfo.environment["SWIFTJS_AGENT_WAIT_MS"] {
        guard let milliseconds = UInt64(configured), milliseconds > 0 else { fail("invalid agent wait deadline") }
        realm.agentWaitMilliseconds = milliseconds
    }
    let options = CommandLine.arguments.dropFirst()
    var args = options.makeIterator()
    let jitDisabled = options.prefix(while: { $0 != "--" }).contains(where: { $0 == "--useJIT=false" || $0 == "--useJIT=0" }) || ProcessInfo.processInfo.environment["JSC_useJIT"] == "false"
    var inputs: [Input] = []
    var expected: String?
    var mode: String?
    var module = false
    var interactive = false
    var compact = false, canBlock = true
    var bigIntMath = false, dollarVM = false, temporal = false, resources = false, shadowRealm = false
    var asyncStackTrace = true, promiseIsPromise = false, currencyChoices = false, deferredImports = false
    var iteratorMethods: IteratorProposalMethods = []
    var asyncTest = false, watchdogExceptionOK = false
    var watchdogMilliseconds: UInt32 = 10_000
    var collection = ShellCollectionOptions()
    let common = Set(["--useJIT=false", "--useJIT=0", "--useFTLJIT=false", "--validateOptions=true",
                      "--validateExceptionChecks=true", "--validateExceptionChecks=1",
                      "--useFunctionDotArguments=true", "--maxPerThreadStackUsage=1572864"])
    while let arg = args.next() {
        if arg == "--" { break }
        if arg == "-i" { interactive = true; continue }
        if arg == "--test262-async" { asyncTest = true; continue }
        if let separator = arg.firstIndex(of:"=") {
            let key = arg[..<separator]
            let value = arg[arg.index(after:separator)...]
            switch key {
            case "--slowPathAllocsBetweenGCs":
                guard let interval = UInt32(value) else { fail("invalid allocation interval") }
                collection.allocationsBetweenCollections = interval
                continue
            case "--collectContinuouslyPeriodMS":
                guard let period = Double(value), period.isFinite, period >= 0 else { fail("invalid collection period") }
                collection.periodMilliseconds = period
                continue
            case "--collectContinuously", "--scribbleFreeCells", "--verifyHeap", "--sweepSynchronously":
                guard ["true","false","1","0"].contains(value) else { fail("invalid collection option") }
                let enabled = value == "true" || value == "1"
                if key == "--collectContinuously" { collection.continuous = enabled }
                if key == "--scribbleFreeCells" { collection.clearFreedCells = enabled }
                if key == "--verifyHeap" { collection.verifyHeap = enabled }
                // The Swift collector completes each requested sweep at a safepoint.
                continue
            default: break
            }
        }
        if arg.hasPrefix("--useBigIntMathMethods=") || arg.hasPrefix("--useDollarVM=") || arg.hasPrefix("--useTemporal=") || arg.hasPrefix("--useExplicitResourceManagement=") || arg.hasPrefix("--useShadowRealm=") || arg.hasPrefix("--usePromiseIsPromise=") || arg.hasPrefix("--useMoreCurrencyDisplayChoices=") || arg.hasPrefix("--useImportDefer=") {
            let value = arg.split(separator:"=", omittingEmptySubsequences:false).last
            if ["true","1","false","0"].contains(value) {
                let enabled = value == "true" || value == "1"
                if arg.hasPrefix("--useDollarVM=") { dollarVM = enabled }
                else if arg.hasPrefix("--useShadowRealm=") { shadowRealm = enabled }
                else if arg.hasPrefix("--useTemporal=") { temporal = enabled }
                else if arg.hasPrefix("--usePromiseIsPromise=") { promiseIsPromise = enabled }
                else if arg.hasPrefix("--useMoreCurrencyDisplayChoices=") { currencyChoices = enabled }
                else if arg.hasPrefix("--useImportDefer=") { deferredImports = enabled }
                else if arg.hasPrefix("--useExplicitResourceManagement=") { resources = enabled }
                else { bigIntMath = enabled }
                continue
            }
        }
        if let split = arg.firstIndex(of: "="),
           let method = IteratorProposalMethods.shellOption(String(arg[..<split])) {
            switch arg[arg.index(after: split)...] {
            case "true", "1": iteratorMethods.insert(method); continue
            case "false", "0": iteratorMethods.remove(method); continue
            default: break
            }
        }
        if ["--useAsyncStackTrace=true","--useAsyncStackTrace=1","--useAsyncStackTrace=false","--useAsyncStackTrace=0"].contains(arg) {
            asyncStackTrace = arg.hasSuffix("true") || arg.hasSuffix("1")
            continue
        }
        if arg.hasPrefix("--useWasm"), let equals = arg.firstIndex(of:"=") {
            let value = arg[arg.index(after:equals)...]
            if ["true","1","false","0"].contains(value),
               realm.setShellWasmOption(String(arg[..<equals]),enabled:value == "true" || value == "1") { continue }
        }
        if common.contains(arg) { continue }
        if arg == "--watchdog-exception-ok" { watchdogExceptionOK = true; continue }
        if ["--useJSONSourceTextAccess=1","--useJSONSourceTextAccess=true","--useIteratorSequencing=1","--useIteratorSequencing=true"].contains(arg) { continue }
        if arg == "--can-block-is-false" { canBlock = false; continue }
        if arg.hasPrefix("--watchdog="), let ms = UInt32(arg.dropFirst("--watchdog=".count)) {
            watchdogMilliseconds = ms
            continue
        }
        if ["--forceMiniVMMode=true","--forceMiniVMMode=1","--forceMiniVMMode=false","--forceMiniVMMode=0"].contains(arg) {
            compact = arg.hasSuffix("true") || arg.hasSuffix("1"); continue
        }
        // The Swift JSON parser uses an explicit stack in both configurations.
        if ["--useRecursiveJSONParse=0", "--useRecursiveJSONParse=false", "--useRecursiveJSONParse=1", "--useRecursiveJSONParse=true"].contains(arg) { continue }
        // These settings select allocation, GC and dispatch strategies inside native JSC.
        if jitDisabled && inactiveJITOption(arg) { continue }
        // The Swift interpreter emits no machine instructions. Disabling non-SP pointer tagging
        // or JSC's architecture-specific code generation agrees with this execution mode.
        if jitDisabled && ["--allowNonSPTagging=false", "--allowNonSPTagging=0"].contains(arg) { continue }
        if jitDisabled && ["--useGenerationalGC=false", "--useGenerationalGC=0", "--useConcurrentGC=false", "--useConcurrentGC=0",
                           "--useLLIntICs=false", "--useZombieMode=true", "--allowDoubleShape=false",
                           "--alwaysHaveABadTime=true"].contains(arg) { continue }
        let sampling = "--libpasForcePGMWithRate="
        if jitDisabled, arg.hasPrefix(sampling), UInt32(arg.dropFirst(sampling.count)) != nil { continue }
        if arg.hasPrefix("--exception=") { expected = String(arg.dropFirst(12)); continue }
        if arg == "-m" { module = true; continue }
        if arg == "-e" || arg == "-f" {
            guard let contents = args.next() else { fail("missing input") }
            inputs.append(Input(contents: contents, strict: false, inline: arg == "-e", module: module))
        } else if arg.hasPrefix("--strict-file=") || arg.hasPrefix("--module-file=") {
            let contents = String(arg.dropFirst(arg.prefix(while: { $0 != "=" }).count + 1))
            inputs.append(Input(contents: contents, strict: arg.hasPrefix("--strict"), inline: false,
                                module: module || arg.hasPrefix("--module")))
        } else if arg.hasPrefix("-") {
            mode = mode ?? arg
        } else {
            inputs.append(Input(contents: arg, strict: false, inline: false, module: module || arg.hasSuffix(".mjs")))
        }
    }
    if inputs.isEmpty, mode == nil, expected == nil, !asyncTest { interactive = true }
    if inputs.isEmpty && !interactive { fail("no script") }
    func outputLine(_ text: String) {
        if interactive { writeInteractiveOutput(text + "\n") }
        else { print(text) }
    }
    realm.configureShellCollection(collection)
    realm.installModuleLoader(resolve: { specifier, origin in
        guard let parent = URL(string: origin) else { throw ShellFileError.specifier }
        guard specifier.hasPrefix("./") || specifier.hasPrefix("../") || specifier.hasPrefix("/") || specifier.hasPrefix("file:") else {
            let file = parent.isFileURL ? parent.path : origin
            throw ModuleSpecifierError("Module specifier, '\(specifier)' is not absolute and does not start with \"./\" or \"../\". Referenced from: \(file)")
        }
        guard !specifier.utf8.contains(0), let url = URL(string: specifier, relativeTo: parent)?.absoluteURL,
              url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else { throw ShellFileError.specifier }
        return url.standardized.absoluteString
    }, displayName: { URL(string:$0)?.path ?? $0 }, read: { path in
        guard let url = URL(string: path), url.isFileURL else { throw ShellFileError.specifier }
        do { return try readSource(url) }
        catch ShellFileError.open {
            throw ModuleSpecifierError("Could not open file '" + url.path + "'.")
        }
    })
    var asyncCompletions = 0
    var asyncFailed = false
    realm.installTestShell(arguments: Array(IteratorSequence(args)), compact:compact, canBlock:canBlock, watchdogMilliseconds:watchdogMilliseconds, bigIntMath:bigIntMath, dollarVM:dollarVM, temporal:temporal, resources:resources, shadowRealm:shadowRealm, promiseIsPromise:promiseIsPromise, currencyChoices:currencyChoices, deferredImports:deferredImports, iteratorMethods:iteratorMethods, asyncStackTrace:asyncStackTrace, onQuit:{ exit(0) }, readBytes: { path, origin in
        guard !path.isEmpty, !path.utf8.contains(0) else { throw ShellFileError.specifier }
        let parent = origin.flatMap(URL.init(string:))?.deletingLastPathComponent()
        // readFile also serves data files. Bound those reads separately from
        // top-level script evaluation and use the shell's string budget.
        return try Array(readData(URL(fileURLWithPath:path,relativeTo:parent).standardizedFileURL,
                                  limit: 32 * 1_048_576))
    }, readScript: { path, origin in
        guard !path.isEmpty, !path.utf8.contains(0) else { throw ShellFileError.specifier }
        let parent = origin.flatMap(URL.init(string:))?.deletingLastPathComponent()
        let url = URL(fileURLWithPath: path, relativeTo: parent).standardizedFileURL
        return (url.absoluteString, try readSource(url))
    }, output: {
        if $0 == "Test262:AsyncTestComplete" { asyncCompletions += 1 }
        if $0.hasPrefix("Test262:AsyncTestFailure:") { asyncFailed = true }
        outputLine($0)
    })
    for (index, input) in inputs.enumerated() {
        let source: String
        if input.inline {
            source = input.contents
        } else {
            let url = URL(fileURLWithPath: input.contents)
            source = try readSource(url)
        }
        let file = URL(fileURLWithPath: input.inline ? "./[Command Line]" : input.contents).standardized
        // Each inline module has its own identity, including when several share one shell invocation.
        let origin = file.absoluteString + (input.module && input.inline ? "#entry-" + String(index) : "")
        let displayName = input.inline ? "[Command Line]" : (input.module ? file.path : input.contents)
        let result = try realm.runScript(source, strict: input.strict, origin:origin, module:input.module, sourceName:displayName)
        let part = index == inputs.count - 1 ? "test" : "prelude"
        switch result.kind {
        case "unsupported", "limit":
            if watchdogExceptionOK && result.kind == "limit" && result.detail == "shell watchdog" { return }
            fail("\(part) \(result.kind): \(result.detail ?? "")")
        case "error", "throw":
            if let expected, part == "test", mode == nil, try realm.lastExceptionIsInstance(of: expected) { return }
            if part == "prelude", expected != nil { outputLine("Exception: prelude threw") }
            realm.dumpLastShellException(outputLine)
            exit(3)
        case "return": break
        default: fail("unexpected engine result")
        }
    }
    do {
        try realm.runShellTasks(until: { asyncTest && (asyncFailed || asyncCompletions != 0) })
    } catch {
        if watchdogExceptionOK && realm.isShellWatchdog(error) { return }
        guard let message = try realm.shellTaskException(error) else { throw error }
        if let expected { print("Expected uncaught exception with name '\(expected)' but none was thrown") }
        print("Exception: \(message)")
        exit(3)
    }
    if realm.shellAsyncExpected != realm.shellAsyncPassed { exit(3) }
    if asyncTest && (asyncFailed || asyncCompletions != 1) { fail("async test did not complete successfully exactly once") }
    if let expected { fail("missing expected \(expected)") }
    if let mode { fail("unsupported shell option \(mode)") }
    if interactive { try runInteractive(realm) }
}

JavaScriptRealm.runOnCommandLine { realm in
    do { try run(realm) } catch is ShellAssertionAbort { exit(134) } catch { fail("shell I/O or interpreter failure: \(error)") }
}

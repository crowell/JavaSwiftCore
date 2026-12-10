private let rxFlagNames = ["hasIndices","global","ignoreCase","multiline","dotAll","unicode","unicodeSets","sticky"]
let regexStringMethods = ["match","matchAll","search","replace","replaceAll","split"]
let regexStringBuiltins = Dictionary(uniqueKeysWithValues: regexStringMethods.map { ("String.prototype." + $0, $0) })
final class RXIterator {
    let regex: Value, text: Units, global: Bool, unicode: Bool
    var inputCache = RXMatchInput()
    var done = false
    init(_ regex: Value, _ text: Units, _ global: Bool, _ unicode: Bool) {
        self.regex = regex; self.text = text; self.global = global; self.unicode = unicode
    }
}

func rxAdvance(_ text: Units, _ index: Int, unicode: Bool) -> Int {
    if unicode && index+1 < text.count && (0xd800...0xdbff).contains(text[index]) && (0xdc00...0xdfff).contains(text[index+1]) { return index+2 }
    return index+1
}

func rxEscapedSource(_ pattern: Units) -> Units {
    if pattern.isEmpty { return Units("(?:)".utf16) }
    var result: Units = [], escaped = false, inside = false
    for c in pattern {
        if isLineEnd(c) {
            if !escaped { result.append(92) }
            result += (c == 10 ? "n" : c == 13 ? "r" : c == 0x2028 ? "u2028" : "u2029").utf16
        } else {
            if !escaped {
                if c == 47 && !inside { result.append(92) }
                if c == 91 { inside = true }; if c == 93 { inside = false }
            }
            result.append(c)
        }
        escaped = c == 92 && !escaped
    }
    return result
}

private func rxEscapeString(_ units: Units) -> Units {
    var result: Units = [], i = 0
    while i < units.count {
        let c = units[i], n = rxAdvance(units,i,unicode:true)
        if n == i+2 { result += units[i..<n] }
        else if c == 0xa0 || (i == 0 && ((65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c))) || ",-=<>#&!%:;@~'\"` ".utf16.contains(c) {
            let digits = Array("0123456789abcdef".utf16)
            result += [92,120,digits[Int(c/16)],digits[Int(c%16)]]
        } else if "^$\\.*+?()[]{}|/".utf16.contains(c) { result += [92,c] }
        else if (9...13).contains(c) { result += [92,Units("tnvfr".utf16)[Int(c-9)]] }
        else if isJSSpace(c) || (0xd800...0xdfff).contains(c) {
            let digits = String(c,radix:16); result += ("\\u"+String(repeating:"0",count:4-digits.count)+digits).utf16
        } else { result.append(c) }
        i = n
    }
    return result
}

// Scoped to one operation (or iterator) on one immutable input string.
final class RXMatchInput {
    private var cached: RXInput?
    func prepare(_ units: Units, unicode: Bool) -> RXInput {
        if let cached, cached.unicode == unicode { return cached }
        let prepared = RXInput(units,unicode:unicode)
        cached = prepared
        return prepared
    }
}

extension JavaScriptRealm {
    func installRegExp() {
        let proto = installPrototype("RegExp",parent:prototypes["Object"])
        for name in ["source","flags"] + rxFlagNames {
            installGetter(proto,key:.string(Units(name.utf16)),native:"RegExp.prototype.get "+name)
        }
        for name in ["exec","test","toString","compile"] { heap[proto].hidden(name,builtin("RegExp.prototype."+name)) }
        for name in ["match","matchAll","replace","search","split"] {
            let key = PropertyKey.symbol(.wellKnown(name))
            heap[proto].set(key,builtin("RegExp.prototype.[Symbol."+name+"]")); heap[proto].nonEnumerable.insert(key)
        }
        if let ctor = objectID(builtin("RegExp")) {
            installSpecies(ctor, for:"RegExp")
            heap[ctor].hidden("escape",builtin("RegExp.escape"))
            let names = ["input","$_","multiline","$*","lastMatch","$&","lastParen","$+","leftContext","$`","rightContext","$'"] + (1...9).map { "$" + String($0) }
            for name in names {
                let key = PropertyKey.string(Units(name.utf16))
                installGetter(ctor,key:key,native:"RegExp.get "+name)
                if ["input","$_","multiline","$*"].contains(name) { heap[ctor].accessors[key]?.setter = builtin("RegExp.set "+name) }
            }
        }
        if let string = prototypes["String"] {
            for name in regexStringMethods { heap[string].hidden(name,builtin("String.prototype."+name)) }
        }
        let id = heap.count
        appendObject(HeapObject(prototype:prototypes["%IteratorPrototype%"]))
        prototypes["RegExp String Iterator"] = id
        heap[id].hidden("next",builtin("RegExpStringIterator.prototype.next"))
        setTag(id,"RegExp String Iterator")
        let changes = MutationWatch()
        realmRecords[activeRealm].ordinaryStringReplace = changes.observe()
        let names = (["exec", "flags"] + rxFlagNames).map { PropertyKey.string(Units($0.utf16)) }
        let symbols = ["match", "matchAll", "replace", "search", "split"].map { PropertyKey.symbol(.wellKnown($0)) }
        let split = MutationWatch()
        realmRecords[activeRealm].ordinaryRegExpSplit = split.observe()
        heap[proto].regExpPropertyWatches = [
            (Set(names + symbols), changes, false),
            (Set(names + symbols + [.string(Units("constructor".utf16))]), split, false)
        ]
        if let ctor = objectID(builtin("RegExp")) {
            heap[ctor].regExpPropertyWatches = [([.symbol(.wellKnown("species"))], split, false)]
        }
        for parent in ["String", "Object"] {
            if let id = prototypes[parent] {
                heap[id].regExpPropertyWatches = [
                    ([.symbol(.wellKnown("replace"))], changes, true),
                    ([.symbol(.wellKnown("split"))], split, true)
                ]
            }
        }
    }

    func makeRegExp(_ re: JSRegExp) -> Value {
        var object = HeapObject(prototype:prototypes["RegExp"])
        object.regexp = re; object.hidden("lastIndex",.number(0))
        object.permanent.insert(Units("lastIndex".utf16))
        return allocate(object)
    }

    func isRegExp(_ obj: Value) throws -> Bool {
        guard let id = objectID(obj) else { return false }
        let match = try property(obj,.symbol(.wellKnown("match")))
        return match.same(.undefined) ? heap[id].regexp != nil : match.booleanValue(in:self)
    }

    func rxCompile(_ pattern: Value, _ flags: Value) throws -> JSRegExp {
        do { return try JSRegExp(pattern.same(.undefined) ? [] : textValue(pattern), flags.same(.undefined) ? [] : textValue(flags)) }
        catch let error as RXSyntax { throw GuestThrow(value:newError("SyntaxError",message:Units(error.message(literal:false).utf16))) }
    }

    func toLength(_ value: Value) throws -> Int {
        let n = try numberValue(value)
        return n.isNaN || n <= 0 ? 0 : Int(min(n,9_007_199_254_740_991))
    }

    func rxSetIndex(_ value: Value, _ index: Value) throws {
        guard let id = objectID(value) else { throw Problem.js("TypeError") }
        try setProperty(id,Units("lastIndex".utf16),index,throwing:true)
    }

    func matchRanges(_ obj: Value, _ input: Units, cache: RXMatchInput) throws -> (JSRegExp,[Range<Int>?],Range<Int>)? {
        guard let id = objectID(obj), heap[id].regexp != nil else { throw typeError("Builtin RegExp exec can only be called on a RegExp object") }
        let index = try toLength(property(obj,Units("lastIndex".utf16)))
        guard let re = heap[id].regexp else { throw InterpreterFault.invalidProgram }
        let sticky = re.flags.units.contains(121), update = sticky || re.flags.units.contains(103)
        let start = update ? index : 0
        guard start <= input.count,
              let ranges = try re.match(cache.prepare(input,unicode:re.flags.unicode),at:start,sticky:sticky),
              let whole = ranges.first ?? nil else {
            if update { try rxSetIndex(obj,.number(0)) }
            return nil
        }
        if update { try rxSetIndex(obj,.number(Double(whole.upperBound))) }
        regexpInput = input; lastRegExpMatch = (input,ranges)
        return (re,ranges,whole)
    }

    func namedGroups(_ re: JSRegExp, values: [Value]) -> Value {
        if re.names.isEmpty { return .undefined }
        var object = HeapObject(prototype:nil)
        for (name,index) in re.names where object.values[.string(name)] == nil || !values[index].same(.undefined) {
            object.set(name,values[index])
        }
        return allocate(object)
    }

    // This watch covers exec, @@match, flags and all eight flag accessors
    // on the original prototype. An own override or a different prototype
    // must perform the observable Get operations in specification order.
    func ordinaryRegExp(_ id: Int) -> JSRegExp? {
        guard realmRecords[activeRealm].ordinaryStringReplace?.valid == true,
              let proto = prototypes["RegExp"] else { return nil }
        return heap.read(id) { object in
            guard object.realmID == activeRealm, object.prototype == proto,
                  !object.customizedRegExp, object.proxy == nil else { return nil }
            return object.regexp
        }
    }

    func builtinExec(_ obj: Value, _ input: Units, cache: RXMatchInput = RXMatchInput()) throws -> Value {
        guard let (re,ranges,whole) = try matchRanges(obj,input,cache:cache) else { return .null }
        let strings: [Value] = ranges.map { $0.map { .string(Units(input[$0])) } ?? .undefined }
        let result = makeArray(strings)
        guard let array = objectID(result) else { throw InterpreterFault.invalidProgram }
        let named = namedGroups(re, values:strings)
        heap.update(array) { result in
            result.set(Units("index".utf16),.number(Double(whole.lowerBound)))
            result.set(Units("input".utf16),.string(input))
            result.set(Units("groups".utf16),named)
        }
        if re.flags.units.contains(100) {
            let pairs: [Value] = ranges.map { r in
                r.map { makeArray([.number(Double($0.lowerBound)),.number(Double($0.upperBound))]) } ?? .undefined
            }
            let indices = makeArray(pairs), namedIndices = namedGroups(re, values:pairs)
            if let id = objectID(indices) { heap[id].set(Units("groups".utf16),namedIndices) }
            heap[array].set(Units("indices".utf16),indices)
        }
        return result
    }

    func rxExec(_ obj: Value, _ input: Units, cache: RXMatchInput = RXMatchInput(), method: Value? = nil) throws -> Value {
        let exec = try method ?? property(obj,Units("exec".utf16))
        if exec.same(builtin("RegExp.prototype.exec")) { return try builtinExec(obj,input,cache:cache) }
        if isCallable(exec) {
            let result = try invokeCallback(exec,receiver:obj,arguments:[.string(input)])
            guard result.same(.null) || objectID(result) != nil else { throw typeError("The result of RegExp exec must be null or an object") }
            return result
        }
        return try builtinExec(obj,input,cache:cache)
    }

    func regexNative(_ name: String, _ receiver: Value, _ args: [Value], construct: Bool, newTarget target: Value? = nil) throws -> Value {
        if name.hasPrefix("RegExp.prototype.get ") {
            guard let id = objectID(receiver) else { throw Problem.js("TypeError") }
            return try regexGetter(name, receiver, id)
        }
        return try regexOperation(name, receiver, args, construct: construct, newTarget: target)
    }

    // The flags getter invokes up to eight other getters. Give those nested
    // calls a small frame even when the interpreter is built without optimization.
    private func regexGetter(_ name: String, _ receiver: Value, _ id: Int) throws -> Value {
        if name == "RegExp.prototype.get flags" {
            // RXFlags stores the flags in canonical dgimsuvy order.
            if let re = ordinaryRegExp(id) { return .string(re.flags.units) }
            var flags: Units = []
            for (flag, propertyName) in zip("dgimsuvy".utf16, rxFlagNames) {
                if try property(receiver, Units(propertyName.utf16)).booleanValue(in: self) { flags.append(flag) }
            }
            return .string(flags)
        }
        let regexp = heap[id].regexp
        guard regexp != nil || id == prototypes["RegExp"] else { throw Problem.js("TypeError") }
        if name == "RegExp.prototype.get source" { return .string(rxEscapedSource(regexp?.pattern ?? [])) }
        guard let index = rxFlagNames.firstIndex(where: { name == "RegExp.prototype.get " + $0 }) else {
            throw Problem.unsupported(name)
        }
        if let regexp { return .bool(regexp.flags.units.contains(Units("dgimsuvy".utf16)[index])) }
        return .undefined
    }

    private func regexOperation(_ name: String, _ receiver: Value, _ args: [Value], construct: Bool, newTarget target: Value?) throws -> Value {
        let newTarget = target ?? builtin("RegExp")
        let a = args.first ?? .undefined, b = args.count > 1 ? args[1] : .undefined
        if name == "RegExp" {
            let like = try isRegExp(a)
            if !construct && like && b.same(.undefined), try property(a,Units("constructor".utf16)).same(builtin("RegExp")) { return a }
            var source = a, flags = b
            if let id = objectID(a), let re = heap[id].regexp {
                source = .string(re.pattern)
                if b.same(.undefined) { flags = .string(re.flags.units) }
            } else if like {
                source = try property(a,Units("source".utf16))
                if b.same(.undefined) { flags = try property(a,Units("flags".utf16)) }
            }
            let legacy = newTarget.same(builtin("RegExp"))
            let proto = legacy ? prototypes["RegExp"] : try constructorPrototype(newTarget,default:"RegExp")
            let object = try makeRegExp(rxCompile(source,flags))
            if let id = objectID(object) { heap[id].prototype = proto; heap[id].regexpLegacy = legacy }
            return object
        }
        if name == "RegExp.escape" {
            guard case .string(let s) = a else { throw typeError("RegExp.escape requires a string") }
            return .string(rxEscapeString(s))
        }
        if name.hasPrefix("RegExp.get ") || name.hasPrefix("RegExp.set ") {
            let key = String(name.dropFirst(11))
            let multiline = key == "multiline" || key == "$*"
            guard receiver.same(builtin("RegExp")) else {
                let field: String
                switch key {
                case "input", "$_": field = "input"
                case "multiline", "$*": field = "multiline"
                case "lastMatch", "$&": field = "lastMatch"
                case "lastParen", "$+": field = "lastParen"
                case "leftContext", "$`": field = "leftContext"
                case "rightContext", "$'": field = "rightContext"
                default: field = "$N"
                }
                let operation: String
                if name.hasPrefix("RegExp.set ") { operation = "setters require" }
                else if field == "$N" { operation = "getters require" }
                else { operation = field == "input" ? "getter requires" : "getter require" }
                throw typeError("RegExp." + field + " " + operation + " RegExp constructor as |this|")
            }
            if name.hasPrefix("RegExp.set ") {
                if multiline { regexpMultiline = a.booleanValue(in:self) } else { regexpInput = try textValue(a) }
                return .undefined
            }
            if multiline { return .bool(regexpMultiline) }
            if key == "input" || key == "$_" { return .string(regexpInput) }
            guard let (input,ranges) = lastRegExpMatch, let full = ranges.first ?? nil else { return .string([]) }
            let range: Range<Int>?
            switch key {
            case "lastMatch","$&": range = full
            case "leftContext","$`": range = 0..<full.lowerBound
            case "rightContext","$'": range = full.upperBound..<input.count
            case "lastParen","$+": range = ranges.count > 1 ? ranges.last ?? nil : nil
            default: range = Int(key.dropFirst()).flatMap { ranges.indices.contains($0) ? ranges[$0] : nil }
            }
            return .string(range.map { Units(input[$0]) } ?? [])
        }
        guard let id = objectID(receiver) else {
            if name.hasPrefix("RegExp.prototype.[Symbol."), name.hasSuffix("]") {
                let method = name.dropFirst("RegExp.prototype.[Symbol.".count).dropLast()
                throw typeError("RegExp.prototype.@@" + method + " requires that |this| be an Object")
            }
            if name == "RegExp.prototype.test" { throw typeError(name + " requires that |this| be an Object") }
            if name == "RegExp.prototype.exec" { throw typeError("Builtin RegExp exec can only be called on a RegExp object") }
            if name == "RegExp.prototype.toString" { throw typeError("Type error") }
            throw Problem.js("TypeError")
        }
        let re = heap[id].regexp
        switch name {
        case "RegExp.prototype.exec":
            guard re != nil else { throw typeError("Builtin RegExp exec can only be called on a RegExp object") }
            return try builtinExec(receiver,textValue(a))
        case "RegExp.prototype.test": return try .bool(!rxExec(receiver,textValue(a)).same(.null))
        case "RegExp.prototype.toString":
            let source = try textValue(property(receiver,Units("source".utf16)))
            return try .string([47]+source+[47]+textValue(property(receiver,Units("flags".utf16))))
        case "RegExp.prototype.compile":
            guard heap[id].realmID == activeRealm, heap[id].regexpLegacy, re != nil else { throw Problem.js("TypeError") }
            if let other = objectID(a).flatMap({heap[$0].regexp}) {
                guard b.same(.undefined) else { throw Problem.js("TypeError") }
                heap[id].regexp = other
            } else { let compiled = try rxCompile(a,b); heap[id].regexp = compiled }
            try rxSetIndex(receiver,.number(0)); return receiver
        default:
            return try regexSymbol(name,receiver,args)
        }
    }
}

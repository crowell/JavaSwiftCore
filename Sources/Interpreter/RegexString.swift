extension JavaScriptRealm {
    private func rxBump(_ rx: Value, _ text: Units, _ unicode: Bool) throws {
        let index = try toLength(property(rx,Units("lastIndex".utf16)))
        try rxSetIndex(rx,.number(Double(rxAdvance(text,index,unicode:unicode))))
    }

    func regexSymbol(_ name: String, _ receiver: Value, _ args: [Value]) throws -> Value {
        let a = args.first ?? .undefined, b = args.count > 1 ? args[1] : .undefined
        if name == "RegExpStringIterator.prototype.next" {
            guard let id = objectID(receiver), let it = heap[id].regexIterator else { throw Problem.js("TypeError") }
            if it.done { return iteratorResult(.undefined,done:true) }
            let m = try rxExec(it.regex,it.text,cache:it.inputCache)
            if m.same(.null) { it.done = true; return iteratorResult(.undefined,done:true) }
            if !it.global { it.done = true }
            else if try textValue(property(m,Units("0".utf16))).isEmpty { try rxBump(it.regex,it.text,it.unicode) }
            return iteratorResult(m,done:false)
        }
        let text = try textValue(a), cache = RXMatchInput()
        if name.hasSuffix("[Symbol.search]") {
            let previous = try property(receiver,Units("lastIndex".utf16))
            if !sameValue(previous,.number(0)) { try rxSetIndex(receiver,.number(0)) }
            let m = try rxExec(receiver,text), current = try property(receiver,Units("lastIndex".utf16))
            if !sameValue(current,previous) { try rxSetIndex(receiver,previous) }
            return try m.same(.null) ? .number(-1) : property(m,Units("index".utf16))
        }
        if name.hasSuffix("[Symbol.matchAll]") || name.hasSuffix("[Symbol.split]") {
            let split = name.hasSuffix("[Symbol.split]")
            if split, let result = try ordinarySplit(receiver,text:text,limit:b,cache:cache) { return result }
            let ctor = try species(receiver,defaultName:"RegExp")
            let flags = try textValue(property(receiver,Units("flags".utf16)))
            let unicode = flags.contains(117) || flags.contains(118)
            let compiled = try invokeCallback(ctor,receiver:.undefined,arguments:[receiver,.string(split && !flags.contains(121) ? flags+[121] : flags)],newTarget:ctor)
            if !split {
                try rxSetIndex(compiled,.number(Double(toLength(property(receiver,Units("lastIndex".utf16))))))
                var object = HeapObject(prototype:prototypes["RegExp String Iterator"])
                object.regexIterator = RXIterator(compiled,text,flags.contains(103),unicode)
                return allocate(object)
            }
            if let result = try ordinarySplit(compiled,text:text,limit:b,cache:cache) { return result }
            let limit = try b.same(.undefined) ? Int(UInt32.max) : Int(uint32(numberValue(b)))
            var out: [Value] = []
            if limit == 0 { return makeArray(out) }
            if text.isEmpty { return try makeArray(rxExec(compiled,text,cache:cache).same(.null) ? [.string([])] : []) }
            var p = 0, q = 0
            while q < text.count {
                try rxSetIndex(compiled,.number(Double(q)))
                let m = try rxExec(compiled,text,cache:cache)
                if m.same(.null) { q = rxAdvance(text,q,unicode:unicode); continue }
                let end = try min(text.count,toLength(property(compiled,Units("lastIndex".utf16))))
                if end <= p { q = rxAdvance(text,q,unicode:unicode); continue }
                out.append(.string(Units(text[p..<q])))
                if out.count == limit { return makeArray(out) }
                p = end
                let count = try lengthOf(m)
                if count > 1 {
                    for i in 1..<count {
                        out.append(try property(m,Units(String(i).utf16)))
                        if out.count == limit { return makeArray(out) }
                    }
                }
                q = p
            }
            out.append(.string(Units(text[p...])))
            return makeArray(out)
        }
        let replace = name.hasSuffix("[Symbol.replace]")
        let functional = isCallable(b)
        let replacement: Units = try replace && !functional ? textValue(b) : []
        let flags = try textValue(property(receiver,Units("flags".utf16)))
        let global = flags.contains(103), unicode = flags.contains(117) || flags.contains(118)
        if global { try rxSetIndex(receiver,.number(0)) }
        if replace && !functional && !replacement.contains(36), let id = objectID(receiver),
           heap[id].regexp != nil, case .number = heap[id].values[Units("lastIndex".utf16)],
           directDataProperty(id,Units("exec".utf16))?.same(builtin("RegExp.prototype.exec")) == true {
            var out: Units = [], end = 0, count = 0
            repeat {
                guard let (_,_,range) = try matchRanges(receiver,text,cache:cache) else { break }
                count += 1
                guard count <= 100_000 else { throw Problem.limit("regular expression matches") }
                if range.lowerBound >= end {
                    guard out.count + range.lowerBound-end + replacement.count <= 1_048_576 else { throw Problem.limit("replacement string length") }
                    out += text[end..<range.lowerBound]; out += replacement; end = range.upperBound
                }
                if global && range.isEmpty { try rxBump(receiver,text,unicode) }
            } while global
            return .string(out + text[end...])
        }
        var matches: [Value] = []
        repeat {
            let exec = try property(receiver,Units("exec".utf16))
            if !replace && global && exec.same(builtin("RegExp.prototype.exec")) {
                guard let (_,_,range) = try matchRanges(receiver,text,cache:cache) else { break }
                matches.append(.string(Units(text[range])))
                if range.isEmpty { try rxBump(receiver,text,unicode) }
                guard matches.count <= 1_048_576 else { throw Problem.limit("regular expression matches") }
                continue
            }
            let m = try rxExec(receiver,text,cache:cache,method:exec)
            if m.same(.null) { break }
            if !replace && !global { return m }
            if global {
                let hit = try textValue(property(m,Units("0".utf16)))
                matches.append(replace ? m : .string(hit))
                if hit.isEmpty { try rxBump(receiver,text,unicode) }
            } else { matches.append(m) }
            guard matches.count <= 100_000 else { throw Problem.limit("regular expression matches") }
        } while global
        if !replace { return matches.isEmpty ? .null : makeArray(matches) }
        var out: Units = [], next = 0
        for m in matches {
            let n = try lengthOf(m), hit = try textValue(property(m,Units("0".utf16)))
            let pos = try min(text.count,toLength(property(m,Units("index".utf16))))
            var captures: [Value] = []
            if n > 1 {
                for i in 1..<n {
                    let item = try property(m,Units(String(i).utf16))
                    captures.append(try item.same(.undefined) ? item : .string(textValue(item)))
                }
            }
            let groups = try property(m,Units("groups".utf16))
            let subst = try substitution(hit:hit,text:text,pos:pos,captures:captures,groups:groups,replacer:b,replacement:replacement)
            if pos >= next {
                guard out.count + pos-next + subst.count <= 1_048_576 else { throw Problem.limit("replacement string length") }
                out += text[next..<pos]; out += subst; next = min(text.count,pos+hit.count)
            }
        }
        return .string(out + text[next...])
    }

    private func ordinarySplit(_ receiver: Value, text: Units, limit value: Value, cache: RXMatchInput) throws -> Value? {
        guard case .object(let id) = receiver, let re = heap[id].regexp, !heap[id].customizedRegExp else { return nil }
        let realm = realmRecords[heap[id].realmID]
        guard realm.ordinaryRegExpSplit?.valid == true, heap[id].prototype == realm.prototypes["RegExp"] else { return nil }
        let limit: Int
        switch value {
        case .undefined: limit = Int(UInt32.max)
        case .number(let number): limit = Int(uint32(number))
        default: return nil
        }
        if limit == 0 { return makeArray([]) }
        let input = cache.prepare(text,unicode:re.flags.unicode), sticky = re.flags.units.contains(121)
        if text.isEmpty {
            if let ranges = try re.match(input,at:0,sticky:sticky) {
                regexpInput = text
                lastRegExpMatch = (text,ranges)
                return makeArray([])
            }
            return makeArray([.string(text)])
        }
        var pieces: [Value] = [], end = 0, search = 0
        while search < text.count {
            try pollNativeTraversal()
            guard let ranges = try re.match(input,at:search,sticky:sticky), let match = ranges.first ?? nil else {
                if !sticky { break }
                search = rxAdvance(text,search,unicode:re.flags.unicode)
                continue
            }
            // JSC's native search observes terminal matches in its legacy
            // RegExp statics even when no element is appended to the result.
            regexpInput = text
            lastRegExpMatch = (text,ranges)
            if match.lowerBound >= text.count { break }
            if match.upperBound == end {
                search = rxAdvance(text,match.lowerBound,unicode:re.flags.unicode)
                continue
            }
            pieces.append(.string(Units(text[end..<match.lowerBound])))
            if pieces.count == limit { return makeArray(pieces) }
            for capture in ranges.dropFirst() {
                pieces.append(capture.map { .string(Units(text[$0])) } ?? .undefined)
                if pieces.count == limit { return makeArray(pieces) }
            }
            end = match.upperBound
            search = end
        }
        pieces.append(.string(Units(text[end...])))
        return makeArray(pieces)
    }

    private func hasOrdinaryReplace(_ id: Int) -> Bool {
        let object = heap[id]
        guard object.regexp != nil, object.extensible, !object.customizedRegExp,
              case .number = object.values[Units("lastIndex".utf16)] else { return false }
        let realm = realmRecords[object.realmID]
        return realm.ordinaryStringReplace?.valid == true && object.prototype == realm.prototypes["RegExp"]
    }

    private func replaceOrdinaryRegExp(_ id: Int, text: Units, replacer: Value) throws -> Value {
        let callable = isCallable(replacer)
        let replacement: Units = try callable ? [] : textValue(replacer)
        // Replacement coercion can recompile the RegExp. JSC captures its compiled
        // expression after coercion, then uses its own cursor throughout the match.
        guard let re = heap[id].regexp else { throw InterpreterFault.invalidProgram }
        let global = re.flags.units.contains(103), sticky = re.flags.units.contains(121)
        if global { try rxSetIndex(.object(id),.number(0)) }
        let input = RXInput(text, unicode:re.flags.unicode)
        let literal = !callable && !replacement.contains(36)
        // For long inputs JSC collects unnamed matches before calling a JS
        // replacement function. RegExp.$1 exposes this ordering to callbacks.
        let batch = global && text.count >= 4096 && re.names.isEmpty && objectID(replacer).flatMap { heap[$0].closure } != nil
        var pending: [[Range<Int>?]] = [], storedRanges = 0
        var result: Units = [], cursor = 0, lastEnd = 0, count = 0
        func emit(_ ranges: [Range<Int>?], whole: Range<Int>) throws {
            let piece: Units
            if literal { piece = replacement }
            else {
                let values: [Value] = ranges.map { $0.map { .string(Units(text[$0])) } ?? .undefined }
                piece = try substitution(hit:Units(text[whole]),text:text,pos:whole.lowerBound,
                                         captures:Array(values.dropFirst()),groups:namedGroups(re,values:values),
                                         replacer:replacer,replacement:replacement)
            }
            let gap = whole.lowerBound-lastEnd
            guard gap >= 0, result.count + gap <= stringUnitLimit-piece.count else { throw Problem.limit("replacement string length") }
            result.append(contentsOf:text[lastEnd..<whole.lowerBound])
            result.append(contentsOf:piece)
            lastEnd = whole.upperBound
        }
        while cursor <= text.count, let ranges = try re.match(input,at:cursor,sticky:sticky), let whole = ranges.first ?? nil {
            count += 1
            if count & 1023 == 0 { try pollNativeTraversal() }
            regexpInput = text
            lastRegExpMatch = (text,ranges)
            if batch {
                storedRanges += ranges.count
                guard storedRanges <= 1_048_576 else { throw Problem.limit("regular expression capture ranges") }
                pending.append(ranges)
            } else { try emit(ranges,whole:whole) }
            if !global { break }
            cursor = whole.isEmpty ? rxAdvance(text,whole.upperBound,unicode:re.flags.unicode) : whole.upperBound
        }
        if count == 0 { return .string(text) }
        for ranges in pending {
            if let whole = ranges.first ?? nil { try emit(ranges,whole:whole) }
        }
        guard text.count-lastEnd <= stringUnitLimit-result.count else { throw Problem.limit("replacement string length") }
        result.append(contentsOf:text[lastEnd...])
        return .string(result)
    }

    private func substitution(hit: Units, text: Units, pos: Int, captures: [Value], groups: Value,
                              replacer: Value, replacement: Units) throws -> Units {
        if isCallable(replacer) {
            var args: [Value] = [.string(hit)] + captures + [.number(Double(pos)),.string(text)]
            if !groups.same(.undefined) { args.append(groups) }
            return try textValue(invokeCallback(replacer,receiver:.undefined,arguments:args))
        }
        let named = try groups.same(.undefined) ? groups : requireObject(groups)
        var out: Units = [], i = 0, length = 0
        func append(_ piece: Slice<Units>) throws {
            guard piece.count <= Int(Int32.max) - length else {
                throw GuestThrow(value:newError("RangeError",message:Units("Out of memory".utf16)))
            }
            length += piece.count
            if length <= 1_048_576 { out.append(contentsOf:piece) }
        }
        func literal(_ unit: UInt16) throws {
            guard length < Int(Int32.max) else {
                throw GuestThrow(value:newError("RangeError",message:Units("Out of memory".utf16)))
            }
            length += 1
            if length <= 1_048_576 { out.append(unit) }
        }
        while i < replacement.count {
            let c = replacement[i]; i += 1
            guard c == 36 && i < replacement.count else { try literal(c); continue }
            switch replacement[i] {
            case 36: try literal(36)
            case 38: try append(hit[...])
            case 96: try append(text[..<pos])
            case 39: try append(text[min(text.count,pos+hit.count)...])
            case 48...57:
                var n = Int(replacement[i]-48)
                if i+1 < replacement.count, (48...57).contains(replacement[i+1]) {
                    let pair = 10*n + Int(replacement[i+1]-48)
                    if pair > 0 && pair <= captures.count { n = pair; i += 1 }
                }
                if n == 0 || n > captures.count { try literal(36); continue }
                if case .string(let cap) = captures[n-1] { try append(cap[...]) }
            case 60:
                guard !named.same(.undefined), let end = replacement[(i+1)...].firstIndex(of:62) else { try literal(36); continue }
                let value = try property(named,Units(replacement[(i+1)..<end]))
                if !value.same(.undefined) { try append(textValue(value)[...]) }
                i = end
            default: try literal(36); continue
            }
            i += 1
        }
        guard length <= 1_048_576 else { throw Problem.limit("replacement string length") }
        return out
    }

    func regexString(_ method: String, _ receiver: Value, _ args: [Value]) throws -> Value {
        guard !receiver.same(.null), !receiver.same(.undefined) else {
            let message = method == "matchAll" || method == "replaceAll" ? " requires |this| not to be null nor undefined" : " requires that |this| not be null or undefined"
            throw typeError("String.prototype." + method + message)
        }
        let a = args.first ?? .undefined, b = args.count > 1 ? args[1] : .undefined
        // No coercion can run between these checks and RegExpExec. Keep
        // lastIndex conversion, sticky updates, captures and legacy statics
        // in the normal matcher. Global matches need the iteration protocol.
        if method == "match", case .string(let text) = receiver, case .object(let id) = a,
           let re = ordinaryRegExp(id), !re.flags.units.contains(103),
           heap.read(id,{ if case .number = $0.values[Units("lastIndex".utf16)] { true } else { false } }) {
            return try builtinExec(a,text)
        }
        if method == "replace" || method == "replaceAll", let id = objectID(a), hasOrdinaryReplace(id) {
            if method == "replaceAll", heap[id].regexp?.flags.units.contains(103) != true {
                throw typeError("String.prototype.replaceAll argument must not be a non-global regular expression")
            }
            let text = try textValue(receiver)
            if hasOrdinaryReplace(id) { return try replaceOrdinaryRegExp(id,text:text,replacer:b) }
            return try regexSymbol("RegExp.prototype.[Symbol.replace]",a,[.string(text),b])
        }
        let symbol = method == "replaceAll" ? "replace" : method
        if objectID(a) != nil {
            if (method == "matchAll" || method == "replaceAll"), try isRegExp(a) {
                let flags = try property(a,Units("flags".utf16))
                guard !flags.same(.null), !flags.same(.undefined), try textValue(flags).contains(103) else { throw typeError("String.prototype." + method + " argument must not be a non-global regular expression") }
            }
            let callable = try property(a,.symbol(.wellKnown(symbol)))
            if !callable.same(.undefined) && !callable.same(.null) {
                guard isCallable(callable) else {
                    if symbol == "replace" || symbol == "split" { throw typeError("@@" + symbol + " method is not callable") }
                    throw try typeError(callTargetDescription(callable) + " is not a function")
                }
                return try invokeCallback(callable,receiver:a,arguments:[receiver] + (symbol == "replace" || symbol == "split" ? [b] : []))
            }
        }
        let text = try textValue(receiver)
        if ["match","matchAll","search"].contains(method) {
            // RegExpCreate initializes a fresh matcher from ToString(pattern).
            // Only the public RegExp constructor copies an existing matcher’s slots.
            let rx = try makeRegExp(rxCompile(a,method == "matchAll" ? .string([103]) : .undefined))
            let fn = try property(rx,.symbol(.wellKnown(symbol)))
            return try invokeCallback(fn,receiver:rx,arguments:[.string(text)])
        }
        let limit = try method == "split" && !b.same(.undefined) ? Int(uint32(numberValue(b))) : Int(UInt32.max)
        let needle = try textValue(a)
        let replacement: Units = try method == "split" || isCallable(b) ? [] : textValue(b)
        if method == "split" {
            if limit == 0 { return makeArray([]) }
            if a.same(.undefined) { return makeArray([.string(text)]) }
            if needle.isEmpty { return makeArray(text.prefix(limit).map { .string([$0]) }) }
        }
        var i = 0, p = 0, result: Units = [], parts: [Value] = []
        while i <= text.count && needle.count <= text.count-i {
            if !text[i...].starts(with:needle) { i += 1; continue }
            if method == "split" {
                parts.append(.string(Units(text[p..<i])))
                if parts.count == limit { return makeArray(parts) }
            } else {
                result += text[p..<i]
                result += try substitution(hit:needle,text:text,pos:i,captures:[],groups:.undefined,replacer:b,replacement:replacement)
                guard result.count <= 1_048_576 else { throw Problem.limit("replacement string length") }
            }
            p = i+needle.count; i += max(1,needle.count)
            if method == "replace" { break }
        }
        if method == "split" { parts.append(.string(Units(text[p...]))); return makeArray(parts) }
        return .string(result + text[p...])
    }
}

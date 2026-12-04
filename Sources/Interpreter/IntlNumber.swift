struct IntlNumeric {
    let approximate: Double
    let decimal: String?
}

extension JavaScriptRealm {
    func localizedNumber(_ value: Value, args: [Value]) throws -> Value {
        let obj = try intlService(.number, name: "Intl.NumberFormat", receiver: .undefined, args: args, construct: true)
        guard let id = objectID(obj), let s = heap[id].intlService else { throw InterpreterFault.invalidProgram }
        return try numericOutput(s, value: value, parts: false)
    }

    func configureNumeric(_ service: IntlService, options o: IntlOptions, requested: LocaleIdentifier, tag: inout LocaleIdentifier) throws {
        let plural = service.kind == .plural
        _ = try o.text("localeMatcher", choices:["lookup","best fit"])
        var currencyDigits = 0, style = "decimal"
        if plural { service.put("type", try o.text("type", choices:["cardinal","ordinal"], fallback:"cardinal") ?? "cardinal") }
        else {
            service.put("numberingSystem",try resolvedNumberingSystem(options:o,requested:requested,tag:&tag))
            style = try o.text("style", choices:["decimal","percent","currency","unit"], fallback:"decimal") ?? "decimal"
            let currency = try o.text("currency")
            if let currency, currency.utf8.count != 3 || !currency.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }) { throw Problem.js("RangeError") }
            if style == "currency" && currency == nil { throw Problem.js("TypeError") }
            let choices = shellFeatures.currencyChoices ? ["code","symbol","formalSymbol","narrowSymbol","name","never"] : ["code","symbol","narrowSymbol","name"]
            let display = try o.text("currencyDisplay", choices:choices, fallback:"symbol") ?? "symbol"
            let sign = try o.text("currencySign", choices:["standard","accounting"], fallback:"standard") ?? "standard"
            let unit = try o.text("unit")
            if let unit {
                let pieces = unit.components(separatedBy:"-per-")
                guard (1...2).contains(pieces.count), pieces.allSatisfy(sanctionedUnits.contains) else { throw Problem.js("RangeError") }
            }
            if unit == nil && style == "unit" { throw Problem.js("TypeError") }
            let unitDisplay = try o.text("unitDisplay", choices:["short","long","narrow"], fallback:"short") ?? "short"
            service.put("style",style)
            if style == "currency", let code = currency?.uppercased() {
                service.put("currency",code); service.put("currencyDisplay",display); service.put("currencySign",sign)
                currencyDigits = HostNumber.currencyDigits(code)
            }
            if style == "unit", let unit { service.put("unit",unit); service.put("unitDisplay",unitDisplay) }
        }
        let notation = try o.text("notation", choices:["standard","scientific","engineering","compact"], fallback:"standard") ?? "standard"
        if plural {
            let compact = try o.text("compactDisplay", choices:["short","long"], fallback:"short") ?? "short"
            service.put("notation",notation)
            if notation == "compact" { service.put("compactDisplay",compact) }
        }
        if plural { service.put("notation",notation) }
        let minInteger = try o.integer(o.get("minimumIntegerDigits"), from:1, to:21, fallback:1)
        let minF = try o.get("minimumFractionDigits"), maxF = try o.get("maximumFractionDigits")
        let minS = try o.get("minimumSignificantDigits"), maxS = try o.get("maximumSignificantDigits")
        let increment = try o.integer(o.get("roundingIncrement"), from:1,to:5000,fallback:1)
        guard [1,2,5,10,20,25,50,100,200,250,500,1000,2000,2500,5000].contains(increment) else { throw Problem.js("RangeError") }
        let rounding = try o.text("roundingMode", choices:["ceil","floor","expand","trunc","halfCeil","halfFloor","halfExpand","halfTrunc","halfEven"], fallback:"halfExpand") ?? "halfExpand"
        var priority = try o.text("roundingPriority", choices:["auto","morePrecision","lessPrecision"], fallback:"auto") ?? "auto"
        let trailing = try o.text("trailingZeroDisplay", choices:["auto","stripIfInteger"], fallback:"auto") ?? "auto"
        let sig = !minS.same(.undefined) || !maxS.same(.undefined)
        let compactDefault = notation == "compact" && !sig && minF.same(.undefined) && maxF.same(.undefined) && priority == "auto"
        let useSignificant = priority != "auto" || sig || compactDefault, useFraction = priority != "auto" || !sig
        service.put("minimumIntegerDigits",.number(Double(minInteger)))
        if useFraction {
            let lowDefault = style == "currency" && notation == "standard" ? currencyDigits : 0
            let highDefault = increment != 1 || compactDefault ? lowDefault : style == "currency" && notation == "standard" ? currencyDigits : style == "percent" && notation == "standard" ? 0 : 3
            var lo = try o.integer(minF, from:0,to:100,fallback:lowDefault), hi = try o.integer(maxF,from:0,to:100,fallback:highDefault)
            if minF.same(.undefined) { lo = min(lo,hi) }; if maxF.same(.undefined) { hi = max(lo,hi) }
            guard lo <= hi else { throw Problem.js("RangeError") }
            if increment != 1 && lo != hi { throw rangeError("maximumFractionDigits and minimumFractionDigits are different while roundingIncrement is specified") }
            service.put("minimumFractionDigits",.number(Double(lo))); service.put("maximumFractionDigits",.number(Double(hi)))
        }
        if useSignificant {
            guard increment == 1 else { throw Problem.js("TypeError") }
            let lo = try o.integer(minS, from:1,to:21,fallback:1), hi = try o.integer(maxS,from:lo,to:21,fallback:compactDefault ? 2 : 21)
            service.put("minimumSignificantDigits",.number(Double(lo))); service.put("maximumSignificantDigits",.number(Double(hi)))
        }
        if compactDefault { priority = "morePrecision" }
        if !plural {
            let compact = try o.text("compactDisplay", choices:["short","long"], fallback:"short") ?? "short"
            let g = try o.get("useGrouping"), defaultGrouping = notation == "compact" ? "min2" : "auto"
            if g.same(.undefined) { service.put("useGrouping",defaultGrouping) }
            else if g.same(.bool(true)) { service.put("useGrouping","always") }
            else if !g.booleanValue(in:self) { service.put("useGrouping",.bool(false)) }
            else {
                let raw = String(decoding: try textValue(g), as: UTF16.self)
                guard ["auto","always","min2","true","false"].contains(raw) else { throw rangeError(#"useGrouping must be either true, false, "min2", "auto", or "always""#) }
                service.put("useGrouping",["true","false"].contains(raw) ? defaultGrouping : raw)
            }
            service.put("notation",notation); if notation == "compact" { service.put("compactDisplay",compact) }
            service.put("signDisplay",try o.text("signDisplay", choices:["auto","never","always","exceptZero","negative"], fallback:"auto") ?? "auto")
        } else {
            let rules = pluralRules(service)
            service.put("pluralCategories", rules.map(\.0).joined(separator:","))
        }
        service.put("roundingIncrement",.number(Double(increment))); service.put("roundingMode",rounding)
        service.put("roundingPriority",priority); service.put("trailingZeroDisplay",trailing)
    }

    func mathematicalValue(_ v: Value) throws -> IntlNumeric {
        let val = try primitive(v)
        if case .bigint(let n) = val { let s = n.string(); return IntlNumeric(approximate: Double(s) ?? (n.negative ? -.infinity : .infinity), decimal: s) }
        let n = try val.numeric()
        if case .string(let s) = val, let first = s.firstIndex(where: { !isJSSpace($0) }), let last = s.lastIndex(where: { !isJSSpace($0) }) {
            if s[first] == 48, first < last, [66,79,88,98,111,120].contains(s[first+1]),
               let integer = try BigInteger.parse(s) {
                return IntlNumeric(approximate:n,decimal:integer.string())
            }
            let t = String(decoding: s[first...last], as: UTF16.self)
            if t.utf8.allSatisfy({ (48...57).contains($0) || [69,101,43,45,46].contains($0) }), n.isFinite && n != 0 {
                return IntlNumeric(approximate:n, decimal:t)
            }
        }
        return IntlNumeric(approximate:n, decimal:nil)
    }

    func hostNumeric(_ service: IntlService) -> HostNumber {
        if let h = service.hostNumber { return h }
        let h = HostNumber(service); service.hostNumber = h; return h
    }
    func numericOutput(_ service: IntlService, value: Value, parts: Bool) throws -> Value {
        let fields = try exactNumericParts(service, mathematicalValue(value))
        return parts ? intlParts(fields) : .string(Units(fields.flatMap(\.value)))
    }

    func numberRangeOutput(_ service: IntlService, start: Value, end: Value, parts: Bool) throws -> Value {
        guard !start.same(.undefined), !end.same(.undefined) else { throw Problem.js("TypeError") }
        let a = try mathematicalValue(start), b = try mathematicalValue(end)
        guard !a.approximate.isNaN, !b.approximate.isNaN else { throw Problem.js("RangeError") }
        let left = try exactNumericParts(service,a), right = try exactNumericParts(service,b)
        var fields: [IntlPart] = [], sources: [String] = []
        func append(_ part: IntlPart, source: String) { fields.append(part); sources.append(source) }
        if left.flatMap(\.value) == right.flatMap(\.value) {
            let pattern = service.localePattern(LocaleData.numberRangePatterns,key:":approximately") ?? "~{0}"
            for (i, affix) in pattern.components(separatedBy:"{0}").enumerated() {
                if i == 1 { for p in left { append(p,source:"shared") } }
                for p in numberAffix(affix[...],type:"approximatelySign") { append(p,source:"shared") }
            }
        } else {
            let numeric: Set<String> = ["integer","group","decimal","fraction","nan","infinity"]
            func affixes(_ parts: [IntlPart]) -> (prefix: [IntlPart], number: [IntlPart], suffix: [IntlPart]) {
                guard let i = parts.firstIndex(where:{numeric.contains($0.type)}),
                      let j = parts.lastIndex(where:{numeric.contains($0.type)}) else { return ([],parts,[]) }
                return (Array(parts[..<i]),Array(parts[i...j]),Array(parts[(j+1)...]))
            }
            let l = affixes(left), r = affixes(right)
            func same(_ a: [IntlPart], _ b: [IntlPart]) -> Bool {
                a.elementsEqual(b,by:{ $0.type == $1.type && $0.value == $1.value })
            }
            let sameAffixes = same(l.prefix,r.prefix) && same(l.suffix,r.suffix)
            let affix = l.prefix + l.suffix
            let collapse = sameAffixes && (affix.flatMap(\.value).count > 1 || affix.contains { $0.type == "unit" })
            let pattern = service.localePattern(LocaleData.numberRangePatterns,key:":range") ?? "{0}–{1}"
            var separator = pattern.replacingOccurrences(of:"{0}",with:"").replacingOccurrences(of:"{1}",with:"")
            if !collapse && !affix.isEmpty {
                if separator.first?.isWhitespace == false { separator = " " + separator }
                if separator.last?.isWhitespace == false { separator += " " }
            }
            if collapse { for p in l.prefix { append(p,source:"shared") } }
            for p in collapse ? l.number : left { append(p,source:"startRange") }
            append(("literal",Units(separator.utf16)),source:"shared")
            for p in collapse ? r.number : right { append(p,source:"endRange") }
            if collapse { for p in r.suffix { append(p,source:"shared") } }
        }
        return parts ? intlParts(fields,sources:sources) : .string(Units(fields.flatMap(\.value)))
    }

    private func pluralRules(_ s: IntlService) -> [(String,String)] {
        let rules = s.string("type") == "ordinal" ? LocaleData.ordinalRules : LocaleData.cardinalRules
        return (rules[s.tag.base] ?? rules[s.tag.language] ?? "other:").split(separator:";").map { piece in
            let parts = piece.split(separator:":",maxSplits:1,omittingEmptySubsequences:false)
            return (String(parts[0]),String(parts[1]))
        }
    }
    func pluralCategory(_ s: IntlService, decimal text: String, exponent: Int = 0) -> String {
        let rules = pluralRules(s)
        let parts = text.split(separator:".",maxSplits:1,omittingEmptySubsequences:false)
        let f = parts.count > 1 ? String(parts[1]) : ""
        let whole = parts.first.map(String.init) ?? "0"
        let digits = whole + f
        let point = whole.count + exponent
        let integer = point <= 0 ? "0" : String(digits.prefix(point)) + String(repeating:"0",count:max(0,point - digits.count))
        let fraction = String(repeating:"0",count:max(0,-point)) + String(digits.dropFirst(max(0,point)))
        let trimmed = String(fraction.reversed().drop(while: { $0 == "0" }).reversed())
        let operands: [String: Double] = [
            "n": Double(integer + "." + fraction) ?? 0, "i": Double(integer) ?? 0,
            "v": Double(fraction.count), "w": Double(trimmed.count), "f": Double(fraction) ?? 0,
            "t": Double(trimmed) ?? 0, "e": Double(exponent), "c": Double(exponent)
        ]
        for (name, expr) in rules where name != "other" {
            let match = expr.components(separatedBy:" or ").contains(where: { term in
                term.components(separatedBy:" and ").allSatisfy { atom in
                    let p = atom.split(separator:" "); guard p.count >= 3 else { return false }
                    var n = operands[String(p[0])] ?? 0, i = 1
                    if p[i] == "%" { guard p.count >= 5, let mod = Double(p[2]), mod > 0 else { return false }; n = n.truncatingRemainder(dividingBy:mod); i = 3 }
                    let found = n == n.rounded(.down) && p[i+1].split(separator:",").contains { range in
                        let bounds = String(range).components(separatedBy:"..").compactMap { Double($0) }
                        return bounds.first.map { n >= $0 && n <= (bounds.last ?? $0) } ?? false
                    }
                    return p[i] == "!=" ? !found : found
                }
            })
            if match { return name }
        }
        return "other"
    }
    func pluralOutput(_ s: IntlService, start: Value, end: Value?) throws -> Value {
        if let end, start.same(.undefined) || end.same(.undefined) { throw typeError("start or end is undefined") }
        let a = try numberValue(start), b = try end.map(numberValue)
        if let b, a.isNaN || b.isNaN { throw GuestThrow(value:newError("RangeError",message:Units("Passed numbers are out of range".utf16))) }
        func category(_ x: Double) throws -> String {
            guard x.isFinite else { return "other" }
            if s.string("notation") == "compact", let decimal = IntlDecimal(numberText(abs(x)),negative:false) {
                let scale = s.compactExponent(magnitude:decimal.zero ? 0 : decimal.point - 1, width:s.string("compactDisplay","short"))
                let digits = decimal.scaled(exponent:scale).formatted(s)
                let text = digits.integer + (digits.fraction.isEmpty ? "" : "." + digits.fraction)
                return pluralCategory(s,decimal:text,exponent:scale)
            }
            return pluralCategory(s, decimal: try hostNumeric(s).pluralDigits(x,s))
        }
        let left = try category(a)
        guard let b else { return .string(Units(left.utf16)) }
        let right = try category(b)
        let result = a == b ? left : LocaleData.pluralRanges[s.tag.language + ":" + left + ":" + right] ?? "other"
        return .string(Units(result.utf16))
    }
}

extension JavaScriptRealm {
    func relativeOutput(_ service: IntlService, value: Value, unit input: Value, parts: Bool) throws -> Value {
        let amount = try numberValue(value)
        var unit = String(decoding: try textValue(input), as: UTF16.self)
        if unit.hasSuffix("s") { unit.removeLast() }
        guard amount.isFinite, ["second","minute","hour","day","week","month","quarter","year"].contains(unit) else { throw Problem.js("RangeError") }
        let style = service.string("style"), variants = style == "narrow" ? [unit+"-narrow", unit+"-short", unit] :
            style == "short" ? [unit+"-short",unit] : [unit]
        func lookup(_ key: String) -> String? {
            for variant in variants {
                var locale = service.tag.base, seen: Set<String> = []
                while seen.insert(locale).inserted {
                    if let text = LocaleData.relativePatterns[locale+":"+variant+":"+key] { return text }
                    if locale == "root" { break }
                    locale = LocaleData.parents[locale] ?? locale.lastIndex(of:"-").map { String(locale[..<$0]) } ?? "root"
                }
            }
            return nil
        }
        if service.string("numeric") == "auto", abs(amount) <= 2, amount == amount.rounded(),
           let idiom = lookup(String(Int(amount))) {
            let text = Units(idiom.utf16)
            return parts ? intlParts([("literal",text)]) : .string(text)
        }
        let numbers: IntlService, plurals: IntlService
        if let cache = service.relativeNumbers { (numbers,plurals) = cache }
        else {
            numbers = IntlService(.number, tag: service.tag)
            numbers.put("numberingSystem", service.string("numberingSystem")); numbers.put("useGrouping", "auto")
            plurals = IntlService(.plural, tag: service.tag)
            service.relativeNumbers = (numbers,plurals)
        }
        let direction = amount.sign == .minus ? "past:" : "future:"
        let category = try pluralOutput(plurals, start: .number(abs(amount)), end: nil)
        guard case .string(let key) = category,
              let template = lookup(direction+String(decoding:key, as:UTF16.self)) ?? lookup(direction+"other") else { throw InterpreterFault.invalidProgram }
        let fields: [IntlPart]
        if let slot = template.range(of:"{0}") {
            let formatted = try hostNumeric(numbers).format(IntlNumeric(approximate: abs(amount), decimal: nil), numbers)
            let left = Units(template[..<slot.lowerBound].utf16), right = Units(template[slot.upperBound...].utf16)
            fields = (left.isEmpty ? [] : [("literal",left)]) + formatted + (right.isEmpty ? [] : [("literal",right)])
        } else { fields = [("literal",Units(template.utf16))] }
        return parts ? intlParts(fields, unit:unit) : .string(Units(fields.flatMap(\.value)))
    }
}

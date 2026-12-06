enum IntlKind: String, CaseIterable {
    case duration = "Intl.DurationFormat"
    case display = "Intl.DisplayNames"
    case relative = "Intl.RelativeTimeFormat", segmenter = "Intl.Segmenter", dateTime = "Intl.DateTimeFormat", collator = "Intl.Collator", list = "Intl.ListFormat", number = "Intl.NumberFormat", plural = "Intl.PluralRules"
}

struct IntlOptions {
    let realm: JavaScriptRealm, object: Value
    func get(_ key: String) throws -> Value {
        try object.same(.undefined) ? .undefined : realm.property(object, Units(key.utf16))
    }
    func text(_ key: String, choices: [String]? = nil, fallback: String? = nil, either: Bool = true) throws -> String? {
        let v = try get(key)
        if v.same(.undefined) { return fallback }
        let s = String(decoding: try realm.textValue(v), as: UTF16.self)
        if let choices, !choices.contains(s), let last = choices.last {
            let prefix = choices.dropLast().map { "\"" + $0 + "\"" }.joined(separator:", ")
            let rest = choices.count < 3 ? " or " : ", or "
            throw realm.rangeError(key + (either ? " must be either " : " must be ") + prefix + rest + "\"" + last + "\"")
        }
        return s
    }
    func integer(_ raw: Value, from: Int, to: Int, fallback: Int, name: String? = nil) throws -> Int {
        if raw.same(.undefined) { return fallback }
        let d = try realm.numberValue(raw)
        guard d >= Double(from), d <= Double(to) else {
            if let name { throw realm.rangeError(name + " is out of range") }
            throw Problem.js("RangeError")
        }
        return Int(d.rounded(.down))
    }
}

final class IntlService {
    let kind: IntlKind
    var tag: LocaleIdentifier
    var options: [(String, Value)] = []
    var bound: Value?
    var relativeNumbers: (IntlService, IntlService)?
    var temporalFormats: [TemporalFormatKind:HostDateFormat] = [:]
    var temporalFormatOptions: TemporalFormatOptions?
    var hostDate: HostDateFormat?
    var hostNumber: HostNumber?
    var numberAndAffixFormats: (number: IntlService, affix: IntlService)?
    init(_ kind: IntlKind, tag: LocaleIdentifier) { self.kind = kind; self.tag = tag }
    func put(_ key: String, _ value: Value) {
        if let i = options.firstIndex(where: { $0.0 == key }) { options[i].1 = value }
        else { options.append((key,value)) }
    }
    func put(_ key: String, _ string: String) { put(key,.string(Units(string.utf16))) }
    func get(_ k: String) -> Value { options.first(where: { $0.0 == k })?.1 ?? .undefined }
    func string(_ k: String, _ fallback: String = "") -> String {
        if case .string(let s) = get(k) { return String(decoding: s, as: UTF16.self) }
        return fallback
    }
    func int(_ k: String, _ fallback: Int) -> Int {
        if case .number(let n) = get(k) { return Int(n) }; return fallback
    }
}

typealias IntlPart = (type: String, value: Units)

extension JavaScriptRealm {
    func installIntlServices(_ intl: Int) {
        nextSymbolID += 1
        realmRecords[activeRealm].intlFallback = .local(nextSymbolID,Units("IntlLegacyConstructedSymbol".utf16))
        for kind in IntlKind.allCases {
            let full = kind.rawValue, proto = installPrototype(full, parent: prototypes["Object"], global: false)
            heap[intl].hidden(String(full.dropFirst(5)), builtin(full)); setTag(proto,full)
            if let ctor = objectID(builtin(full)) { heap[ctor].hidden("supportedLocalesOf", builtin(full + ".supportedLocalesOf")) }
            var methods = ["resolvedOptions"]
            switch kind {
            case .display: methods.append("of")
            case .collator: installGetter(proto, key: .string(Units("compare".utf16)), native: full + ".prototype.get compare")
            case .segmenter: methods.append("segment")
            case .list, .relative, .duration: methods += ["format","formatToParts"]
            case .plural: methods += ["select","selectRange"]
            case .number, .dateTime:
                methods += ["formatToParts","formatRange","formatRangeToParts"]
                installGetter(proto, key: .string(Units("format".utf16)), native: full + ".prototype.get format")
            }
            for m in methods { heap[proto].hidden(m, builtin(full + ".prototype." + m)) }
        }
    }

    func intlService(_ kind: IntlKind, name: String, receiver: Value, args: [Value], construct: Bool, dateDefaults: String = "date", dateZone: String? = nil) throws -> Value {
        let a = args.first ?? .undefined, b = args.dropFirst().first ?? .undefined
        if name == kind.rawValue || name.hasSuffix(".supportedLocalesOf") {
            if name == kind.rawValue && !construct && kind != .collator && kind != .number && kind != .dateTime { throw Problem.js("TypeError") }
            let locales = try localeList(a)
            if name == kind.rawValue, !b.same(.undefined), objectID(b) == nil, kind == .display || kind == .list || kind == .plural || kind == .segmenter || kind == .duration { throw typeError("options argument is not an object or undefined") }
            let opts = try IntlOptions(realm: self, object: b.same(.undefined) ? .undefined : requireObject(b))
            if name.hasSuffix(".supportedLocalesOf") {
                _ = try opts.text("localeMatcher", choices: ["lookup","best fit"])
                return makeArray(locales.filter { HostText.languages.contains($0.language) }.map { .string(Units($0.identifier.utf16)) })
            }
            let requested = try locales.first { HostText.languages.contains($0.language) } ?? shellPreferredLocale ?? LocaleIdentifier(HostText.defaultLocale)
            var tag = requested
            tag.keywords = [:]; tag.attributes = []; tag.extensions = [:]
            let service = IntlService(kind, tag: tag)
            service.put("locale", tag.base)
            switch kind {
            case .duration: try configureDuration(service, options: opts, requested: requested, tag: &tag)
            case .display:
                _ = try opts.text("localeMatcher", choices: ["lookup", "best fit"])
                service.put("style", try opts.text("style", choices: ["narrow", "short", "long"], fallback: "long") ?? "long")
                guard let type = try opts.text("type", choices: ["language", "region", "script", "currency", "calendar", "dateTimeField"]) else { throw typeError("type must not be undefined") }
                service.put("type", type)
                service.put("fallback", try opts.text("fallback", choices: ["code", "none"], fallback: "code") ?? "code")
                let form = try opts.text("languageDisplay", choices: ["dialect", "standard"], fallback: "dialect")
                if type == "language" { service.put("languageDisplay", form ?? "dialect") }
            case .relative:
                _ = try opts.text("localeMatcher", choices: ["lookup","best fit"])
                let numberingSystem = try resolvedNumberingSystem(options:opts,requested:requested,tag:&tag)
                service.put("style", try opts.text("style", choices: ["long","short","narrow"], fallback: "long") ?? "long")
                service.put("numeric", try opts.text("numeric", choices: ["auto","always"], fallback: "always") ?? "always")
                service.put("numberingSystem",numberingSystem)
            case .segmenter:
                _ = try opts.text("localeMatcher", choices: ["lookup","best fit"])
                service.put("granularity", try opts.text("granularity", choices: ["grapheme","word","sentence"], fallback: "grapheme") ?? "grapheme")
            case .dateTime: try configureDateTime(service, options: opts, requested: requested, tag: &tag, defaults: dateDefaults, dateZone:dateZone)
            case .collator:
                let usage = try opts.text("usage", choices:["sort","search"], fallback:"sort") ?? "sort"
                _ = try opts.text("localeMatcher", choices:["lookup","best fit"])
                let co = try opts.text("collation")
                if let co { try validateUnicodeType(co, option:"collation") }
                let numeric = try opts.get("numeric"), caseFirst = try opts.text("caseFirst", choices:["upper","lower","false"])
                let sensitivity = try opts.text("sensitivity", choices:["base","accent","case","variant"], fallback:"variant") ?? "variant"
                let punctuation = try opts.get("ignorePunctuation")
                let supported = Set(LocaleIdentifier.list(LocaleData.collations[tag.language]) + LocaleIdentifier.list(LocaleData.collations["root"])).intersection(LocaleIdentifier.list(LocaleData.keywordValues["co"]))
                let selected = usage == "search" ? nil : [co?.lowercased(), requested.keywords["co"]].compactMap { $0 }.first(where: supported.contains)
                if let selected, requested.keywords["co"] == selected { tag.keywords["co"] = selected }
                let first = caseFirst ?? requested.keywords["kf"].flatMap { ["upper","lower","false"].contains($0) ? $0 : nil } ?? "false"
                let kn = requested.keywords["kn"].flatMap { value -> Bool? in
                    if value.isEmpty || value == "true" { return true }
                    return value == "false" ? false : nil
                }
                let num = numeric.same(.undefined) ? kn ?? false : numeric.booleanValue(in:self)
                if let kn, kn == num { tag.keywords["kn"] = kn ? "true" : "false" }
                if requested.keywords["kf"] == first { tag.keywords["kf"] = first }
                service.put("usage",usage); service.put("sensitivity",sensitivity)
                service.put("ignorePunctuation", .bool(punctuation.same(.undefined) ? tag.language == "th" : punctuation.booleanValue(in:self)))
                service.put("collation",selected ?? "default"); service.put("numeric",.bool(num)); service.put("caseFirst",first)
            case .list:
                _ = try opts.text("localeMatcher", choices:["lookup","best fit"])
                service.put("type", try opts.text("type", choices:["conjunction","disjunction","unit"], fallback:"conjunction") ?? "conjunction")
                service.put("style", try opts.text("style", choices:["long","short","narrow"], fallback:"long") ?? "long")
            case .number, .plural:
                try configureNumeric(service, options: opts, requested: requested, tag: &tag)
            }
            service.tag = tag; service.put("locale", tag.identifier)
            let result = allocate(HeapObject(slots: .init(intlService:service),prototype:prototypes[kind.rawValue]))
            if !construct, kind == .number || kind == .dateTime, let id = objectID(receiver),
               try ordinaryInstanceOf(receiver,builtin(kind.rawValue)), let key = realmRecords[activeRealm].intlFallback {
                try defineOwn(id,.symbol(key),PropertyDescriptor(enumerable:false,configurable:false,writable:false,value:result))
                return receiver
            }
            return result
        }
        let method = String(name.dropFirst(kind.rawValue.count + ".prototype.".count))
        var holder = receiver
        if kind == .number || kind == .dateTime, method == "get format" || method == "resolvedOptions",
           let id = objectID(receiver), heap[id].intlService?.kind != kind,
           try ordinaryInstanceOf(receiver,builtin(kind.rawValue)), let key = realmRecords[activeRealm].intlFallback {
            holder = try property(receiver,.symbol(key))
        }
        guard let id = objectID(holder), let service = heap[id].intlService, service.kind == kind else {
            throw typeError(name + " called on value that's not a " + String(kind.rawValue.dropFirst(5)))
        }
        if method == "resolvedOptions" {
            var o = HeapObject(prototype: prototypes["Object"])
            for (key, val) in service.options {
                if key == "pluralCategories", case .string(let s) = val {
                    o.set(Units(key.utf16), makeArray(String(decoding: s, as: UTF16.self).split(separator:",").map { .string(Units($0.utf16)) }))
                } else { o.set(Units(key.utf16), val) }
            }
            return allocate(o)
        }
        if method.hasPrefix("get ") {
            if let fn = service.bound { return fn }
            let length = kind == .collator ? 2 : 1
            let methodName = kind == .collator ? "compare" : "format"
            let target = nativeClosure(length:length,name:methodName,capturedValues:[]) { r, receiver, args in
                guard let id = r.objectID(receiver), let service = r.heap[id].intlService, service.kind == kind else {
                    throw r.typeError(kind.rawValue + ".prototype." + methodName + " called on value that's not a " + String(kind.rawValue.dropFirst(5)))
                }
                let a = args.first ?? .undefined
                if kind == .collator {
                    let left = try r.textValue(a), right = try r.textValue(args.dropFirst().first ?? .undefined)
                    return .number(Double(HostText.collate(left, right, service)))
                }
                if kind == .dateTime { return try r.dateOutput(service, start: a, end: nil, parts: false) }
                return try r.numericOutput(service, value: a, parts: false)
            }
            let record = BoundFunction(target:target,receiver:holder,arguments:[])
            let fn = makeBoundFunction(record,prototype:prototypes["Function"],length:Double(length),name:[])
            service.bound = fn
            return fn
        }
        if kind == .duration { return try durationOutput(service, input: a, parts: method == "formatToParts") }
        if kind == .display { return try service.displayName(String(decoding: textValue(a), as: UTF16.self), in:self) }
        if kind == .relative { return try relativeOutput(service, value: a, unit: b, parts: method == "formatToParts") }
        if kind == .segmenter { return try makeSegments(textValue(a), granularity: service.string("granularity")) }
        if kind == .dateTime { return try dateOutput(service, start: a, end: method.contains("Range") ? b : nil, parts: method.hasSuffix("Parts")) }
        if kind == .list { return try localeListOutput(service, input: a, parts: method == "formatToParts") }
        if kind == .plural { return try pluralOutput(service, start: a, end: method == "selectRange" ? b : nil) }
        if method == "formatToParts" { return try numericOutput(service, value: a, parts: true) }
        return try numberRangeOutput(service, start: a, end: b, parts: method == "formatRangeToParts")
    }

    func validateUnicodeType(_ text: String, option: String) throws {
        let fields = text.split(separator: "-", omittingEmptySubsequences: false)
        guard !fields.isEmpty, fields.allSatisfy({ (3...8).contains($0.utf8.count) && $0.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) } }) else { throw rangeError(option + " is not a well-formed " + (option == "numberingSystem" ? "numbering system" : option) + " value") }
    }
    func intlParts(_ parts: [IntlPart], sources: [String]? = nil, unit: String? = nil) -> Value {
        makeArray(parts.enumerated().map { i, part in
            var obj = HeapObject(prototype: prototypes["Object"])
            obj.set(Units("type".utf16), .string(Units(part.type.utf16))); obj.set(Units("value".utf16), .string(part.value))
            if let unit, part.type != "literal" { obj.set(Units("unit".utf16), .string(Units(unit.utf16))) }
            if let sources { obj.set(Units("source".utf16), .string(Units(sources[i].utf16))) }
            return allocate(obj)
        })
    }

    private func localeListOutput(_ service: IntlService, input: Value, parts: Bool) throws -> Value {
        var items: [Units] = []
        if !input.same(.undefined) {
            let it = try iteration(input, keys: false)
            while let v = try next(it) {
                guard case .string(let s) = v else { _ = try? close(it); throw Problem.js("TypeError") }
                guard items.count < 1_048_576 else { throw Problem.limit("formatted list length") }
                items.append(s)
            }
        }
        let fields = try listParts(items, locale: service.tag, type: service.string("type"), style: service.string("style"))
        return parts ? intlParts(fields) : .string(Units(fields.flatMap(\.value)))
    }

    func listParts(_ items: [Units], locale tag: LocaleIdentifier, type typ: String, style: String) throws -> [IntlPart] {
        guard let last = items.last else { return [] }
        let key = typ == "conjunction" ? "standard" : typ == "disjunction" ? "or" : "unit"
        func pattern(_ which: String) -> String {
            // Apple's Finnish unit-list patterns use spaces between short units and
            // before the final conjunction in lists of three or more long units.
            if tag.language == "fi" && key == "unit",
               style != "long" || which == "start" || which == "middle" { return "{0} {1}" }
            let variant = style == "long" ? key : key+"-"+style
            var next: String? = variant, shapes: Set<String> = []
            while let shape = next, shapes.insert(shape).inserted {
                next = LocaleData.listAliases[shape]
                var locale = tag.base
                var visited: Set<String> = []
                while visited.insert(locale).inserted {
                    if let value = LocaleData.listPatterns[locale+":"+shape+":"+which] { return value }
                    if locale == "root" { break }
                    if let parent = LocaleData.parents[locale] { locale = parent }
                    else if let dash = locale.lastIndex(of:"-") { locale = String(locale[..<dash]) } else { locale = "root" }
                }
            }
            return "{0}, {1}"
        }
        var result: [IntlPart] = [], suffix: [Units] = []
        for i in 0..<items.count-1 {
            let which = items.count == 2 ? "2" : i == 0 ? "start" : i == items.count-2 ? "end" : "middle"
            let tmpl = pattern(which)
            guard let left = tmpl.range(of:"{0}"), let right = tmpl.range(of:"{1}"), left.upperBound <= right.lowerBound else { throw Problem.unsupported("list pattern order") }
            let prefix = Units(tmpl[..<left.lowerBound].utf16)
            if !prefix.isEmpty { result.append(("literal",prefix)) }
            result.append(("element",items[i]))
            var separator = String(tmpl[left.upperBound..<right.lowerBound])
            if tag.language == "es" && i == items.count-2 {
                let word = String(decoding: last, as: UTF16.self).lowercased()
                if separator.hasSuffix(" y "), (word.hasPrefix("i") || word.hasPrefix("hi")) && !(word.hasPrefix("hia") || word.hasPrefix("hie")) { separator = String(separator.dropLast(3))+" e " }
                if separator.hasSuffix(" o "), word.hasPrefix("o") || word.hasPrefix("ho") || word.hasPrefix("8") || word == "11" { separator = String(separator.dropLast(3))+" u " }
            }
            if !separator.isEmpty { result.append(("literal",Units(separator.utf16))) }
            let trailing = Units(tmpl[right.upperBound...].utf16)
            if !trailing.isEmpty { suffix.append(trailing) }
        }
        result.append(("element",last))
        for s in suffix.reversed() { result.append(("literal",s)) }
        return result
    }
}

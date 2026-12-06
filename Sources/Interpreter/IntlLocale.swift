let sanctionedUnits = """
acre bit byte celsius centimeter day degree fahrenheit fluid-ounce foot gallon gigabit gigabyte gram hectare hour inch kilobit kilobyte kilogram kilometer liter megabit megabyte meter microsecond mile mile-scandinavian milliliter millimeter millisecond minute month nanosecond ounce percent petabyte pound second stone terabit terabyte week yard year
""".split(separator: " ").map(String.init)
private let localeKeys = ["calendar":"ca", "caseFirst":"kf", "collation":"co", "firstDayOfWeek":"fw", "hourCycle":"hc", "numeric":"kn", "numberingSystem":"nu"]
private let weekdays = ["mon","tue","wed","thu","fri","sat","sun"]

extension JavaScriptRealm {
    func installIntl() {
        let intl = allocate(HeapObject(prototype: prototypes["Object"]))
        guard let id = objectID(intl) else { return }
        heap[global].hidden("Intl", intl); setTag(id, "Intl")
        installIntlServices(id)
        installSegments()
        for name in ["getCanonicalLocales","supportedValuesOf"] { heap[id].hidden(name, builtin("Intl." + name)) }
        let name = "Intl.Locale", proto = installPrototype(name, parent: prototypes["Object"], global: false)
        heap[id].hidden("Locale", builtin(name)); setTag(proto,name)
        for field in ["baseName","language","script","region","variants"] + localeKeys.keys.sorted() {
            installGetter(proto, key: .string(Units(field.utf16)), native: name + ".prototype.get " + field)
        }
        for m in ["maximize","minimize","toString","getCalendars","getCollations","getHourCycles","getNumberingSystems","getTimeZones","getTextInfo","getWeekInfo"] {
            heap[proto].hidden(m, builtin(name + ".prototype." + m))
        }
    }

    func localeList(_ value: Value) throws -> [LocaleIdentifier] {
        func parse(_ units: Units) throws -> LocaleIdentifier {
            let text = String(decoding:units,as:UTF16.self)
            do { return try LocaleIdentifier(text) }
            catch Problem.js("RangeError", nil) { throw rangeError("invalid language tag: " + text) }
        }
        if value.same(.undefined) { return [] }
        if case .string(let s) = value { return try [parse(s)] }
        if let id = objectID(value), let tag = heap[id].locale { return [tag] }
        let obj = try requireObject(value), n = try toLength(property(obj, Units("length".utf16)))
        var locales: [LocaleIdentifier] = [], seen: Set<String> = []
        for i in 0..<n {
            guard i < 1_048_576 else { throw Problem.limit("locale list length") }
            let key = Units(String(i).utf16)
            if try !hasProperty(obj, key) { continue }
            let v = try property(obj,key)
            let tag: LocaleIdentifier
            if let id = objectID(v), let loc = heap[id].locale { tag = loc }
            else {
                if objectID(v) == nil, case .string = v {} else if objectID(v) == nil { throw Problem.js("TypeError") }
                tag = try parse(textValue(v))
            }
            if seen.insert(tag.identifier).inserted { locales.append(tag) }
        }
        return locales
    }

    func intlLocale(_ name: String, _ receiver: Value, _ args: [Value], construct: Bool) throws -> Value {
        let a = args.first ?? .undefined, b = args.dropFirst().first ?? .undefined
        func string(_ s: String?) -> Value { s.map { .string(Units($0.utf16)) } ?? .undefined }
        func list(_ values: [String]) -> Value { makeArray(values.map { string($0) }) }
        if name == "Intl.getCanonicalLocales" { return try list(localeList(a).map(\.identifier)) }
        if name == "Intl.supportedValuesOf" {
            switch String(decoding: try textValue(a), as: UTF16.self) {
            case "calendar": return list(HostDateFormat.supportedCalendars)
            case "collation": return list(Array(Set(LocaleData.collations.values.flatMap { LocaleIdentifier.list($0) }).intersection(LocaleIdentifier.list(LocaleData.keywordValues["co"]))).sorted())
            case "currency": return list(HostText.currencies)
            case "numberingSystem": return list(LocaleData.digits.keys.sorted())
            case "timeZone":
                let regions = LocaleData.regionZones.filter { $0.key != "001" }.values
                let offsets = LocaleData.zoneNames.values.filter { ($0.hasPrefix("Etc/GMT+") || $0.hasPrefix("Etc/GMT-")) && Int($0.dropFirst(8)).map({ $0 > 0 }) == true }
                return list(Set(regions.flatMap { LocaleIdentifier.list($0) } + offsets + ["UTC"]).sorted())
            case "unit": return list(sanctionedUnits)
            default: throw Problem.js("RangeError")
            }
        }
        if name == "Intl.Locale" {
            guard construct else { throw Problem.js("TypeError") }
            let initial: String
            if let id = objectID(a), let tag = heap[id].locale { initial = tag.identifier }
            else {
                if case .string = a {} else if objectID(a) == nil { throw Problem.js("TypeError") }
                initial = try String(decoding: textValue(a), as: UTF16.self)
            }
            var tag = try LocaleIdentifier(initial, forLocaleObject:true)
            if !b.same(.undefined) {
                let opts = try requireObject(b)
                for field in ["language","script","region","variants","calendar","collation","firstDayOfWeek","hourCycle","caseFirst","numeric","numberingSystem"] {
                    let v = try property(opts, Units(field.utf16))
                    if v.same(.undefined) { continue }
                    if field == "numeric" { tag.keywords["kn"] = v.booleanValue(in:self) ? "true" : "false"; continue }
                    let raw = String(decoding: try textValue(v), as: UTF16.self), low = raw.lowercased()
                    switch field {
                    case "language":
                        let part = try LocaleIdentifier(raw)
                        guard part.language.lowercased() == low || LocaleData.languageAliases[low] != nil, !raw.contains("-") else { throw Problem.js("RangeError") }
                        tag.language = low
                        tag.languageSubtag = low
                    case "script":
                        guard raw.utf8.count == 4, raw.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }) else { throw Problem.js("RangeError") }
                        tag.script = raw.prefix(1).uppercased() + raw.dropFirst().lowercased()
                    case "region":
                        let part = try LocaleIdentifier("und-" + raw)
                        guard !raw.contains("-"), part.region != nil else { throw Problem.js("RangeError") }
                        tag.region = raw.uppercased()
                        tag.regionSubtag = tag.region
                    case "variants":
                        let part = try LocaleIdentifier("und-" + raw)
                        guard part.variants.count == raw.split(separator: "-").count else { throw Problem.js("RangeError") }; tag.variants = part.variants
                    default:
                        var option = raw
                        if field == "firstDayOfWeek", let i = Int(raw), String(i) == raw, (0...7).contains(i) { option = weekdays[(i+6)%7] }
                        if field == "hourCycle" && !["h11","h12","h23","h24"].contains(option) || field == "caseFirst" && !["upper","lower","false"].contains(option) { throw Problem.js("RangeError") }
                        let components = option.split(separator: "-", omittingEmptySubsequences: false)
                        guard !components.isEmpty, components.allSatisfy({ (3...8).contains($0.utf8.count) && $0.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) } }) else { throw Problem.js("RangeError") }
                        if let key = localeKeys[field] { tag.keywords[key] = LocaleIdentifier.keyword(key, option.lowercased()) }
                    }
                }
                tag.canonicalize()
            }
            return allocate(HeapObject(slots: .init(locale: tag), prototype: prototypes["Intl.Locale"]))
        }
        guard let id = objectID(receiver), let tag = heap[id].locale else { throw Problem.js("TypeError") }
        let method = String(name.dropFirst("Intl.Locale.prototype.".count))
        if let field = method.hasPrefix("get ") ? String(method.dropFirst(4)) : nil {
            switch field {
            case "baseName": return string(tag.base)
            case "language": return string(tag.languageSubtag ?? tag.language)
            case "script": return string(tag.script)
            case "region": return string(tag.regionSubtag ?? tag.region)
            case "variants": return tag.variants.isEmpty ? .undefined : string(tag.variants.joined(separator: "-"))
            case "caseFirst": return string(tag.keywords["kf"].map { $0 == "true" ? "" : $0 })
            case "numeric": return .bool(tag.keywords["kn"].map { $0.isEmpty || $0 == "true" } ?? false)
            default: return string(localeKeys[field].flatMap { tag.keywords[$0] }.map { $0.isEmpty || $0 == "true" ? "yes" : $0 })
            }
        }
        let region = tag.region ?? tag.maximized().region ?? "001"
        switch method {
        case "toString": return string(tag.identifier)
        case "maximize", "minimize":
            return allocate(HeapObject(slots: .init(locale: method == "maximize" ? tag.maximized() : tag.minimized()), prototype: prototypes["Intl.Locale"]))
        case "getCalendars": return list(tag.keywords["ca"].map { [$0] } ?? LocaleIdentifier.list(LocaleData.calendars[region] ?? LocaleData.calendars["001"]))
        case "getCollations":
            if let value = tag.keywords["co"] { return list([value]) }
            var seen: Set<String> = [], values: [String] = []
            let script = tag.script ?? tag.maximized().script
            let candidates = [tag.base] + (script.map { [tag.language + "-" + $0] } ?? []) + [tag.language, "root"]
            let preferred = candidates.lazy.compactMap { LocaleData.defaultCollations[$0] }.first
            for id in candidates {
                for item in LocaleIdentifier.list(LocaleData.collations[id]) where seen.insert(item).inserted { values.append(item) }
            }
            if let preferred, let index = values.firstIndex(of:preferred), index != 0 {
                values.remove(at:index)
                values.insert(preferred,at:0)
            }
            return list(values)
        case "getHourCycles":
            if let cycle = tag.keywords["hc"] { return list([cycle]) }
            if let digits = tag.keywords["nu"], !LocaleIdentifier.list(LocaleData.keywordValues["nu"]).contains(digits) {
                throw typeError("invalid locale")
            }
            return list([HostText.hourCycle(tag.base)])
        case "getNumberingSystems": return list([tag.keywords["nu"] ?? HostText.numberingSystem(tag.base)])
        case "getTimeZones": return (tag.regionSubtag ?? tag.region).map { list(LocaleIdentifier.list(LocaleData.regionZones[$0])) } ?? .undefined
        case "getTextInfo", "getWeekInfo":
            var obj = HeapObject(prototype: prototypes["Object"])
            if method == "getTextInfo" { obj.set(Units("direction".utf16), string(HostText.rightToLeft(tag.identifier) ? "rtl" : "ltr")) }
            else {
                func day(_ table: [String: String], override: String? = nil) -> Int {
                    (weekdays.firstIndex(of: override.flatMap { weekdays.contains($0) ? $0 : nil } ?? table[region] ?? table["001"] ?? "mon") ?? 0)+1
                }
                let from = day(LocaleData.weekendStart), to = day(LocaleData.weekendEnd)
                let days = (1...7).filter { from <= to ? (from...to).contains($0) : $0 >= from || $0 <= to }
                obj.set(Units("firstDay".utf16), .number(Double(day(LocaleData.firstDay, override: tag.keywords["fw"]))))
                obj.set(Units("weekend".utf16), makeArray(days.map { .number(Double($0)) }))
            }
            return allocate(obj)
        default: throw InterpreterFault.invalidProgram
        }
    }
}

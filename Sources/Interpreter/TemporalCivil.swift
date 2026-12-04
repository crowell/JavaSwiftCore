// Store the day and the clock separately. Both are exact even at Temporal's
// endpoints, where a single Double would lose the sub-millisecond fraction.
struct TemporalCivil: Equatable {
    let day: Int
    let time: Int
    let calendar: String

    static let constructors: Set<String> = ["Temporal.PlainDate","Temporal.PlainDateTime","Temporal.ZonedDateTime","Temporal.PlainYearMonth","Temporal.PlainMonthDay"]
    static let dateFields = ["calendarId","year","month","day","monthCode","dayOfWeek","dayOfYear","weekOfYear","yearOfWeek","daysInWeek","daysInMonth","daysInYear","monthsInYear","inLeapYear","era","eraYear"]
    static let types: [(String,[String],[String],[String])] = {
        let common = ["equals","toString","toJSON","valueOf","toLocaleString","withCalendar","add","subtract","with","since","until"]
        return [
            ("PlainMonthDay", ["with","equals","toPlainDate","toString","toJSON","toLocaleString","valueOf"],["calendarId","monthCode","day"],["from"]),
            ("PlainYearMonth", ["equals","toString","toJSON","valueOf","toLocaleString","add","subtract","with","since","until","toPlainDate"],["calendarId","year","month","monthCode","daysInMonth","daysInYear","monthsInYear","inLeapYear","era","eraYear"],["from","compare"]),
            ("PlainDate",common + ["toPlainDateTime","toZonedDateTime","toPlainMonthDay","toPlainYearMonth"],dateFields,["from","compare"]),
            ("PlainDateTime",common + ["round","withPlainTime","toPlainTime","toPlainDate","toZonedDateTime"],dateFields + PlainClock.names,["from","compare"]),
            ("ZonedDateTime",["with","until","since","round","getTimeZoneTransition","toLocaleString","equals","toString","toJSON","valueOf","toInstant","toPlainDate","toPlainDateTime","toPlainTime","withTimeZone","withCalendar","startOfDay","withPlainTime","add","subtract"],
             dateFields + PlainClock.names + ["epochMilliseconds","epochNanoseconds","timeZoneId","offset","offsetNanoseconds","hoursInDay"],["from","compare"])
        ]
    }()
    static let arities: [String:Int] = {
        var arities: [String:Int] = [:]
        for (name,methods,_,statics) in types {
            let prefix = "Temporal." + name
            arities[prefix] = name == "PlainDate" || name == "PlainDateTime" ? 3 : 2
            if name == "PlainMonthDay" || name == "PlainYearMonth" { arities[prefix + ".prototype.toPlainDate"] = 1 }
            for method in statics { arities[prefix + "." + method] = method == "compare" ? 2 : 1 }
            for method in methods where ["equals","with","withTimeZone","withCalendar","add","subtract","since","until","round","getTimeZoneTransition","toZonedDateTime"].contains(method) {
                arities[prefix + ".prototype." + method] = 1
            }
        }
        return arities
    }()

    var fields: [Double] {
        let date = JSCalendar.parts(Double(day)*JSCalendar.day).fields
        return [date[0],date[1]+1,date[2]]
    }
    var weekday: Int { ((day + 3) % 7 + 7) % 7 + 1 }
    static func days(_ y: Double,_ m: Double,_ d: Double) -> Double {
        JSCalendar.make([y,m-1,d,0,0,0,0]) / JSCalendar.day
    }
    static func monthLength(_ y: Double,_ m: Double) -> Double { days(y,m+1,1) - days(y,m,1) }
    var milliseconds: Double { Double(day)*JSCalendar.day + Double(time / 1_000_000) }
    func coordinate() throws -> BigInteger {
        try BigInteger.from(Double(day)).times(BigInteger.from(Double(PlainClock.day))).adding(BigInteger.from(Double(time)))
    }
}

extension JavaScriptRealm {
    func calendarID(_ value: Value, identifierOnly: Bool = false) throws -> String {
        if value.same(.undefined) { return "iso8601" }
        if !identifierOnly, let id = objectID(value) {
            switch heap[id].temporal?.value {
            case .civil(let date,_), .partial(let date,_): return date.calendar
            case .zoned(_,_,let calendar): return calendar
            default: break
            }
        }
        guard case .string(let raw) = value else { throw typeError("calendar must be a string") }
        func resolve(_ text: String) -> String? {
            let id = LocaleIdentifier.keyword("ca",text.lowercased())
            return id == "iso8601" || LocaleIdentifier.list(LocaleData.keywordValues["ca"]).contains(id) ? id : nil
        }
        if let id = resolve(String(decoding:raw,as:UTF16.self)) { return id }
        guard !identifierOnly else { throw rangeError("invalid calendar identifier") }
        var parser = InstantStringParser(raw)
        if let parsed = parser.civilDateTime(), let id = resolve(parsed.calendar) { return id }
        parser = InstantStringParser(raw)
        if let parsed = parser.zonedDateTime(), let id = resolve(parsed.calendar) { return id }
        parser = InstantStringParser(raw)
        if (try parser.parse()) != nil, let id = resolve(parser.calendarAnnotation ?? "iso8601") { return id }
        for mode in [true,false] {
            if let partial = parser.partialDate(monthDay:mode) {
                guard resolve(partial.calendar) == "iso8601" else { throw rangeError("abbreviated date requires the ISO calendar") }
                return "iso8601"
            }
        }
        parser = InstantStringParser(raw)
        if parser.plainTime() != nil, let id = resolve(parser.calendarAnnotation ?? "iso8601") { return id }
        throw rangeError("invalid calendar identifier")
    }

    // Calendar suitability is checked after reading fields and overflow options.
    // Negative values retain the leap-month marker of a grammatical month code.
    func temporalMonthCode(_ value: Value) throws -> Double {
        guard case .string(let raw) = try primitive(value,preferString:true) else { throw typeError("monthCode must be a string") }
        guard raw.count == 3 || raw.count == 4 && raw[3] == 76,
              raw[0] == 77, (48...57).contains(raw[1]), (48...57).contains(raw[2]) else { throw rangeError("invalid monthCode") }
        let month = Double(Int(raw[1]-48)*10 + Int(raw[2]-48))
        return raw.count == 4 ? -month : month
    }

    func checkedCivil(_ day: Double, time: Int, calendar: String, dateOnly: Bool) throws -> TemporalCivil {
        guard day >= -100_000_001, day <= 100_000_000,
              dateOnly || day != -100_000_001 || time > 0 else { throw rangeError("date is out of range") }
        return TemporalCivil(day:Int(day),time:dateOnly ? 0 : time,calendar:calendar)
    }

    func civilFields(_ fields: [Double], time: Int, calendar: String, dateOnly: Bool, constrain: Bool) throws -> TemporalCivil {
        let year = fields[0], month = min(12,max(1,fields[1]))
        guard abs(year) <= 275_761, constrain || month == fields[1] else { throw rangeError("date is out of range") }
        let date = min(TemporalCivil.monthLength(year,month),max(1,fields[2]))
        guard constrain || date == fields[2] else { throw rangeError("day is out of range") }
        return try checkedCivil(TemporalCivil.days(year,month,date),time:time,calendar:calendar,dateOnly:dateOnly)
    }

    func localCivil(_ epoch: BigInteger, zone: String, calendar: String) throws -> TemporalCivil {
        let (s,_) = try TemporalScale.split(epoch,by:TemporalScale.second)
        let offset = try DateHost.zoneOffset(zone,at:TemporalScale.number(s))
        let local = try epoch.adding(BigInteger.from(Double(offset)).times(TemporalScale.second))
        let (day,time) = try TemporalScale.split(local,by:BigInteger.from(Double(PlainClock.day)))
        return TemporalCivil(day:Int(TemporalScale.number(day)),time:Int(TemporalScale.number(time)),calendar:calendar)
    }

    func civilConstructor(_ name: String, _ args: [Value]) throws -> TemporalValue {
        func arg(_ i: Int) -> Value { i < args.count ? args[i] : .undefined }
        if name == "Temporal.ZonedDateTime" {
            let epoch = try checkedEpoch(coerceBigInt(arg(0)))
            guard case .string(let name) = arg(1) else { throw typeError("timeZone must be a string") }
            let zone = try HostDateFormat.zone(String(decoding:name,as:UTF16.self))
            return try .zoned(epoch,zone:zone,calendar:calendarID(arg(2),identifierOnly:true))
        }
        if name == "Temporal.PlainMonthDay" || name == "Temporal.PlainYearMonth" {
            let monthDay = name == "Temporal.PlainMonthDay"
            let first = try timeInteger(arg(0)), second = try timeInteger(arg(1))
            let calendar = try calendarID(arg(2),identifierOnly:true)
            let reference = try arg(3).same(.undefined) ? (monthDay ? 1972.0 : 1.0) : timeInteger(arg(3))
            let fields = monthDay ? [reference,first,second] : [first,second,reference]
            return try .partial(monthDay ? civilFields(fields,time:0,calendar:calendar,dateOnly:true,constrain:false) : yearMonthFields(fields,calendar:calendar,constrain:false),monthDay:monthDay)
        }
        let dateOnly = name == "Temporal.PlainDate"
        let fields = try (0..<3).map { try timeInteger(arg($0)) }
        var clock = [Double](repeating:0,count:6)
        if !dateOnly {
            for i in clock.indices where !arg(i+3).same(.undefined) { clock[i] = try timeInteger(arg(i+3)) }
        }
        let calendar = try calendarID(arg(dateOnly ? 3 : 9),identifierOnly:true)
        let time = try timeFromFields(clock,constrain:false)
        return try .civil(civilFields(fields,time:time,calendar:calendar,dateOnly:dateOnly,constrain:false),dateOnly:dateOnly)
    }

    struct CivilFields {
        let calendar: String
        var date: [Double]
        var clock: [Double]
        var supplied = Set<String>()
        var era: String?
        var eraYear: Double?
        var monthCode: Double?
        var offset: Units?
        var zone: String?
    }

    func prepareCivilFields(_ object: Value, base: TemporalCivil?, dateOnly: Bool, includeOffset: Bool = false,
                            readZone: Bool = false, requireZone: Bool = false, yearMonth: Bool = false, calendarHint: String? = nil) throws -> CivilFields {
        let calendar = try calendarHint ?? base?.calendar ?? calendarID(property(object,Units("calendar".utf16)))
        var bag = CivilFields(calendar:calendar,date:base?.fields ?? [0,0,0],
                              clock:PlainClock.names.indices.map { Double(PlainClock.field(base?.time ?? 0,$0)) })
        var names = yearMonth ? ["month","monthCode","year"] : ["day","month","monthCode","year"]
        if calendarHasEra(calendar) { names += ["era","eraYear"] }
        if let base, let cal = RegionalCalendar(calendar) {
            guard let f = cal.fields(on:base.day) else { throw rangeError("calendar date is out of range") }
            bag.date = [Double(f.year),Double(f.month),Double(f.day)]
            bag.monthCode = Double(f.code)
        }
        if !dateOnly { names += PlainClock.names }
        if includeOffset { names.append("offset") }
        if readZone { names.append("timeZone") }
        for key in names.sorted() {
            let v = try property(object,Units(key.utf16))
            if v.same(.undefined) {
                if key == "timeZone" && requireZone { throw typeError("timeZone is required") }
                continue
            }
            bag.supplied.insert(key)
            switch key {
            case "era":
                guard case .string(let name) = try primitive(v,preferString:true) else { throw typeError("era must be a string") }
                bag.era = String(decoding:name,as:UTF16.self)
            case "eraYear": bag.eraYear = try timeInteger(v,property:true)
            case "timeZone": bag.zone = try temporalZone(v)
            case "offset":
                guard case .string(let s) = try primitive(v,preferString:true) else { throw typeError("offset must be a string") }
                _ = try parseTemporalOffset(s)
                bag.offset = s
            case "monthCode": bag.monthCode = try temporalMonthCode(v)
            case "year","month","day":
                let n = try timeInteger(v,property:true)
                if key != "year" && n < 1 { throw rangeError(key + " must be a positive integer") }
                bag.date[key == "year" ? 0 : key == "month" ? 1 : 2] = n
            default:
                guard let index = PlainClock.names.firstIndex(of:key) else { throw InterpreterFault.invalidProgram }
                bag.clock[index] = try timeInteger(v,property:true)
            }
        }
        if bag.supplied.contains("month") && !bag.supplied.contains("monthCode") { bag.monthCode = nil }
        if base != nil && bag.supplied.isEmpty { throw typeError("missing date fields") }
        return bag
    }

    func resolveCivilFields(_ bag: CivilFields, partial: Bool, dateOnly: Bool, constrain: Bool) throws -> TemporalCivil {
        if bag.calendar != "iso8601" { return try regionalDate(bag,partial:partial,dateOnly:dateOnly,constrain:constrain) }
        let seen = bag.supplied
        guard partial || seen.contains("year") && seen.contains("day") && (seen.contains("month") || bag.monthCode != nil) else {
            throw typeError("missing required date fields")
        }
        var fields = bag.date
        if let code = bag.monthCode {
            guard (1...12).contains(code) else { throw rangeError("invalid monthCode for calendar") }
            if seen.contains("month") && fields[1] != code { throw rangeError("month and monthCode must agree") }
            fields[1] = code
        }
        return try civilFields(fields,time:timeFromFields(bag.clock,constrain:constrain),calendar:bag.calendar,dateOnly:dateOnly,constrain:constrain)
    }

    func civilFromBag(_ object: Value, base: TemporalCivil?, dateOnly: Bool, options: Value) throws -> TemporalCivil {
        let bag = try prepareCivilFields(object,base:base,dateOnly:dateOnly)
        return try resolveCivilFields(bag,partial:base != nil,dateOnly:dateOnly,constrain:constrainTime(options))
    }

    func parseTemporalOffset(_ text: Units?) throws -> Int? {
        guard let text else { return nil }
        var parser = InstantStringParser(text)
        guard let n = parser.offsetNanoseconds() else { throw rangeError("invalid offset") }
        return n
    }

    func toCivil(_ value: Value, dateOnly: Bool, options: Value = .undefined) throws -> TemporalCivil {
        if let id = objectID(value) {
            let civil: TemporalCivil
            switch heap[id].temporal?.value {
            case .civil(let date,_): civil = date
            case .zoned(let epoch,let zone,let calendar): civil = try localCivil(epoch,zone:zone,calendar:calendar)
            default: return try civilFromBag(value,base:nil,dateOnly:dateOnly,options:options)
            }
            _ = try constrainTime(options)
            return try checkedCivil(Double(civil.day),time:civil.time,calendar:civil.calendar,dateOnly:dateOnly)
        }
        guard case .string(let text) = value else { throw typeError("date requires an object or string") }
        var parser = InstantStringParser(text)
        guard let input = parser.civilDateTime() else { throw rangeError("invalid date string") }
        let calendar = try calendarID(.string(Units(input.calendar.utf16)),identifierOnly:true)
        _ = try constrainTime(options)
        return try civilFields(input.fields,time:input.time,calendar:calendar,dateOnly:dateOnly,constrain:false)
    }

    func makeCivil(_ date: TemporalCivil, dateOnly: Bool) -> Value {
        temporalObject(.civil(dateOnly ? TemporalCivil(day:date.day,time:0,calendar:date.calendar) : date,dateOnly:dateOnly),prototype:prototypes[dateOnly ? "Temporal.PlainDate" : "Temporal.PlainDateTime"])
    }

    func civilGetter(_ key: String,_ civil: TemporalCivil) throws -> Value {
        if key == "calendarId" { return .string(Units(civil.calendar.utf16)) }
        if let i = PlainClock.names.firstIndex(of:key) { return .number(Double(PlainClock.field(civil.time,i))) }
        if key == "dayOfWeek" { return .number(Double(civil.weekday)) }
        if key == "daysInWeek" { return .number(7) }
        let f = civil.fields, y = f[0], m = f[1], d = f[2]
        if civil.calendar != "iso8601" && civil.calendar != "gregory" {
            if key == "weekOfYear" || key == "yearOfWeek" { return .undefined }
            if key == "dayOfYear" { return .number(Double(civil.day) - TemporalCivil.days(y,1,1) + 1) }
            guard let cal = RegionalCalendar(civil.calendar) else { throw Problem.unsupported("calendar fields for " + civil.calendar) }
            guard let field = cal.fields(on:civil.day) else { throw rangeError("calendar date is out of range") }
            switch key {
            case "year": return .number(Double(field.year))
            case "month": return .number(Double(field.month))
            case "day": return .number(Double(field.day))
            case "monthCode":
                let code = String(abs(field.code)+100).dropFirst()
                return .string(Units(("M" + code + (field.code < 0 ? "L" : "")).utf16))
            case "era": return field.era.map { .string(Units($0.utf16)) } ?? .undefined
            case "eraYear": return field.eraYear.map { .number(Double($0)) } ?? .undefined
            case "daysInYear": return .number(Double(field.daysInYear))
            case "daysInMonth": return .number(Double(field.daysInMonth))
            case "monthsInYear": return .number(Double(field.monthsInYear))
            case "inLeapYear": return .bool(field.leap)
            default: throw InterpreterFault.invalidProgram
            }
        }
        switch key {
        case "year": return .number(y)
        case "month": return .number(m)
        case "day": return .number(d)
        case "monthCode": return .string(Units(("M" + String(String(Int(m)+100).dropFirst())).utf16))
        case "dayOfYear": return .number(Double(civil.day) - TemporalCivil.days(y,1,1) + 1)
        case "daysInMonth": return .number(TemporalCivil.monthLength(y,m))
        case "monthsInYear": return .number(12)
        case "inLeapYear","daysInYear":
            let days = TemporalCivil.days(y+1,1,1) - TemporalCivil.days(y,1,1)
            return key == "inLeapYear" ? .bool(days == 366) : .number(days)
        case "era","eraYear":
            guard civil.calendar == "gregory" else { return .undefined }
            return key == "era" ? .string(Units((y <= 0 ? "bce" : "ce").utf16)) : .number(y <= 0 ? 1-y : y)
        case "weekOfYear","yearOfWeek":
            guard civil.calendar == "iso8601" else { return .undefined }
            let thursday = civil.day + 4 - civil.weekday
            let year = JSCalendar.parts(Double(thursday)*JSCalendar.day).fields[0]
            let week = ((Double(thursday) - TemporalCivil.days(year,1,1)) / 7).rounded(.down) + 1
            return .number(key == "weekOfYear" ? week : year)
        default: throw InterpreterFault.invalidProgram
        }
    }

    func dateChoice(_ options: Value,_ name: String,allowed: [String],fallback: String) throws -> String {
        let value = try temporalOption(options,name)
        if value.same(.undefined) { return fallback }
        let text = try String(decoding:textValue(value),as:UTF16.self)
        guard allowed.contains(text) else { throw rangeError("Invalid " + name + " option") }
        return text
    }

    func resolveCivil(_ date: TemporalCivil, zone: String, disambiguation: String = "compatible", offset: Int? = nil, policy: String = "ignore", offsetInMinutes: Bool = false, startOfDay: Bool = false, checkResult: Bool = true) throws -> BigInteger {
        func bounded(_ value: BigInteger) throws -> BigInteger { try checkResult ? checkedEpoch(value) : value }
        let local = try date.coordinate()
        func candidate(_ nanos: Int) throws -> BigInteger { try local.adding(BigInteger.from(-Double(nanos))) }
        if let offset, policy == "use" { return try bounded(candidate(offset)) }
        if offset != nil && (policy == "prefer" || policy == "reject"), abs(date.day) > 100_000_000 {
            throw rangeError("local date is outside the supported range")
        }
        let utc = date.milliseconds / 1000
        let before = try DateHost.zoneOffset(zone,at:utc - 86_400), after = try DateHost.zoneOffset(zone,at:utc + 86_400)
        var valid: [BigInteger] = []
        for seconds in (before == after ? [before] : [max(before,after),min(before,after)]) where try DateHost.zoneOffset(zone,at:utc - Double(seconds)) == seconds {
            let n = try candidate(seconds * 1_000_000_000)
            let match = offsetInMinutes ? Int((Double(seconds)/60).rounded()) * 60 : seconds
            if let offset, policy != "ignore", offset == seconds * 1_000_000_000 || offset == match * 1_000_000_000 { return try bounded(n) }
            valid.append(n)
        }
        if offset != nil && policy == "reject" { throw rangeError("offset does not match the time zone") }
        if valid.count == 1 { return try bounded(valid[0]) }
        guard startOfDay || disambiguation != "reject" else { throw rangeError("ambiguous or nonexistent local time") }
        if valid.count == 2 { return try bounded(!startOfDay && disambiguation == "later" ? max(valid[0],valid[1]) : min(valid[0],valid[1])) }
        if startOfDay && after > before {
            // Midnight is in a gap. The civil date begins at the transition itself.
            var low = utc - Double(after), high = utc - Double(before)
            while high - low > 1 {
                let mid = ((low + high)/2).rounded(.down)
                if try DateHost.zoneOffset(zone,at:mid) == before { low = mid } else { high = mid }
            }
            return try bounded(BigInteger.from(high).times(TemporalScale.second))
        }
        return try bounded(candidate((disambiguation == "earlier" ? after : before) * 1_000_000_000))
    }

    func toZoned(_ value: Value, options: Value = .undefined) throws -> (BigInteger,String,String) {
        let date: TemporalCivil, zone: String, offset: Int?, utc: Bool, minuteOffset: Bool, dayOnly: Bool
        if let id = objectID(value) {
            if case .zoned(let epoch,let z,let c) = heap[id].temporal?.value {
                _ = try zoneOptions(options)
                return (epoch,z,c)
            }
            let bag = try prepareCivilFields(value,base:nil,dateOnly:false,includeOffset:true,readZone:true,requireZone:true)
            let (disambiguation,policy,constrain) = try zoneOptions(options)
            date = try resolveCivilFields(bag,partial:false,dateOnly:false,constrain:constrain)
            guard let z = bag.zone else { throw typeError("timeZone is required") }
            return try (resolveCivil(date,zone:z,disambiguation:disambiguation,offset:parseTemporalOffset(bag.offset),policy:policy),z,bag.calendar)
        } else {
            guard case .string(let string) = value else { throw typeError("ZonedDateTime requires an object or a string") }
            var parser = InstantStringParser(string)
            guard let input = parser.zonedDateTime() else { throw rangeError("invalid zoned date-time string") }
            zone = try temporalZone(.string(Units(input.zone.utf16)))
            offset = input.offset
            utc = input.utc
            minuteOffset = input.offsetInMinutes
            dayOnly = !parser.hasDateTimeSeparator
            date = try civilFields(input.fields,time:input.time,calendar:calendarID(.string(Units(input.calendar.utf16)),identifierOnly:true),dateOnly:false,constrain:false)
        }
        let (disambiguation,policy,_) = try zoneOptions(options)
        return try (resolveCivil(date,zone:zone,disambiguation:disambiguation,offset:offset,policy:utc ? "use" : policy,offsetInMinutes:minuteOffset,startOfDay:dayOnly),zone,date.calendar)
    }

    func zoneOptions(_ value: Value, defaultOffset: String = "reject") throws -> (String,String,Bool) {
        let options = try temporalOptions(value)
        let disambiguation = try dateChoice(options,"disambiguation",allowed:["compatible","earlier","later","reject"],fallback:"compatible")
        let offset = try dateChoice(options,"offset",allowed:["use","prefer","ignore","reject"],fallback:defaultOffset)
        return try (disambiguation,offset,constrainTime(options))
    }

    private func offsetText(_ seconds: Int) -> String {
        let n = abs(seconds)
        func pair(_ x: Int) -> String { String(String(100+x).dropFirst()) }
        return (seconds < 0 ? "-" : "+") + pair(n / 3600) + ":" + pair(n / 60 % 60) + (n % 60 == 0 ? "" : ":" + pair(n % 60))
    }

    func shiftedDate(_ civil: TemporalCivil, duration: [Double], dateOnly: Bool, constrain: Bool) throws -> TemporalCivil {
        let baseDay: Int
        if duration[0] == 0 && duration[1] == 0 { baseDay = civil.day }
        else if !RegionalCalendar.usesLunisolarArithmetic(civil.calendar) {
            let fields = civil.fields, m = fields[1] - 1 + duration[1], year = fields[0] + duration[0] + (m/12).rounded(.down)
            let month = (m.truncatingRemainder(dividingBy:12) + 12).truncatingRemainder(dividingBy:12) + 1
            baseDay = try civilFields([year,month,fields[2]],time:civil.time,calendar:civil.calendar,dateOnly:dateOnly,constrain:constrain).day
        } else {
            baseDay = try shiftedRegionalDay(civil,years:duration[0],months:duration[1],constrain:constrain)
        }
        let ns = try durationNanoseconds(duration).adding(BigInteger.from(Double(civil.time)))
        let day = try BigInteger.from(Double(PlainClock.day))
        let (days,clock) = try dateOnly ? ns.divided(day) : TemporalScale.split(ns,by:day)
        return try checkedCivil(Double(baseDay) + duration[2]*7 + TemporalScale.number(days),time:Int(TemporalScale.number(clock)),calendar:civil.calendar,dateOnly:dateOnly)
    }

    func civilString(_ civil: TemporalCivil, dateOnly: Bool, zone: String?, epoch: BigInteger?, options argument: Value) throws -> String {
        let options = try temporalOptions(argument)
        let display = try dateChoice(options,"calendarName",allowed:["auto","always","never","critical"],fallback:"auto")
        var day = civil.day, time = civil.time, digits: Int?, smallest: Int?
        var offsetMode = "auto", zoneMode = "auto"
        var displayEpoch = epoch
        if !dateOnly {
            let requestedDigits = try fractionalDigits(options)
            if zone != nil { offsetMode = try dateChoice(options,"offset",allowed:["auto","never"],fallback:"auto") }
            let mode = try roundingMode(options,default:"trunc")
            let unit = try unit(options,"smallestUnit",default:nil,minimum:0)
            if zone != nil { zoneMode = try dateChoice(options,"timeZoneName",allowed:["auto","never","critical"],fallback:"auto") }
            let precision = try temporalPrecision(digits:requestedDigits,smallest:unit,mode:mode,minimum:5)
            digits = precision.0; smallest = precision.1
            if let epoch,let zone {
                let rounded = try roundNanoseconds(epoch,quantum:precision.2,mode:precision.3,signed:false)
                let local = try localCivil(checkedEpoch(rounded),zone:zone,calendar:civil.calendar)
                day = local.day
                time = local.time
                displayEpoch = rounded
            } else {
                let rounded = try roundNanoseconds(BigInteger.from(Double(time)),quantum:precision.2,mode:precision.3,signed:false)
                let n = Int(TemporalScale.number(rounded))
                day += n / PlainClock.day
                time = n % PlainClock.day
                _ = try checkedCivil(Double(day),time:time,calendar:civil.calendar,dateOnly:false)
            }
        }
        let iso = try JSCalendar.format(Double(day)*JSCalendar.day,"toISOString")
        var result = String(iso.prefix { $0 != "T" })
        if !dateOnly { result += "T" + PlainClock.format(time,digits:digits,minutePrecision:smallest == 5) }
        if let zone, let displayEpoch {
            let (s,_) = try TemporalScale.split(displayEpoch,by:TemporalScale.second)
            if offsetMode != "never" {
                let seconds = try DateHost.zoneOffset(zone,at:TemporalScale.number(s))
                result += offsetText(Int((Double(seconds)/60).rounded())*60)
            }
            if zoneMode != "never" { result += (zoneMode == "critical" ? "[!" : "[") + zone + "]" }
        }
        if display != "never", display != "auto" || civil.calendar != "iso8601" { result += (display == "critical" ? "[!" : "[") + "u-ca=" + civil.calendar + "]" }
        return result
    }

    func civilMethod(_ name: String,_ receiver: Value,_ args: [Value]) throws -> Value {
        let parts = name.split(separator:"."), kind = String(parts[1]), method = String(parts.last ?? "")
        let zoned = kind == "ZonedDateTime", dateOnly = kind == "PlainDate"
        let a = args.first ?? .undefined, b = args.count > 1 ? args[1] : .undefined
        func makeZoned(_ epoch: BigInteger,_ zone: String,_ calendar: String) -> Value {
            temporalObject(.zoned(epoch,zone:zone,calendar:calendar),prototype:prototypes["Temporal.ZonedDateTime"])
        }
        if method == "from" {
            if zoned { let (ns,z,c) = try toZoned(a,options:b); return makeZoned(ns,z,c) }
            return try makeCivil(toCivil(a,dateOnly:dateOnly,options:b),dateOnly:dateOnly)
        }
        if method == "compare" {
            let left: BigInteger, right: BigInteger
            if zoned { left = try toZoned(a).0; right = try toZoned(b).0 }
            else { left = try toCivil(a,dateOnly:dateOnly).coordinate(); right = try toCivil(b,dateOnly:dateOnly).coordinate() }
            return .number(left == right ? 0 : left < right ? -1 : 1)
        }
        if method == "valueOf" { throw typeError("Temporal." + kind + ".prototype.valueOf must not be called. To compare " + kind + " values, use Temporal." + kind + ".compare") }
        guard let id = objectID(receiver) else { throw typeError("Invalid receiver for " + name) }
        let civil: TemporalCivil, epoch: BigInteger?, zone: String?
        switch heap[id].temporal?.value {
        case .civil(let v,let only) where !zoned && only == dateOnly: civil = v; epoch = nil; zone = nil
        case .zoned(let n,let z,let calendar) where zoned: civil = try localCivil(n,zone:z,calendar:calendar); epoch = n; zone = z
        default: throw typeError("Invalid receiver for " + name)
        }
        if method.hasPrefix("get ") {
            let key = String(method.dropFirst(4))
            if let epoch, let zone {
                switch key {
                case "epochNanoseconds": return .bigint(epoch)
                case "epochMilliseconds": return try .number(TemporalScale.number(TemporalScale.split(epoch,by:TemporalScale.millisecond).0))
                case "timeZoneId": return .string(Units(zone.utf16))
                case "offset","offsetNanoseconds":
                    let (s,_) = try TemporalScale.split(epoch,by:TemporalScale.second)
                    let n = try DateHost.zoneOffset(zone,at:TemporalScale.number(s))
                    return key == "offset" ? .string(Units(offsetText(n).utf16)) : .number(Double(n)*1e9)
                case "hoursInDay":
                    let today = try resolveCivil(TemporalCivil(day:civil.day,time:0,calendar:civil.calendar),zone:zone,startOfDay:true)
                    let tomorrow = try resolveCivil(TemporalCivil(day:civil.day+1,time:0,calendar:civil.calendar),zone:zone,startOfDay:true)
                    return try .number(TemporalScale.number(tomorrow.adding(today.negated))/3_600_000_000_000)
                default: break
                }
            }
            return try civilGetter(key,civil)
        }
        switch method {
        case "equals":
            if let epoch,let zone {
                let (n,z,c) = try toZoned(a)
                let zMatch = sameZone(z,zone)
                return .bool(n == epoch && zMatch && c == civil.calendar)
            }
            return try .bool(civil == toCivil(a,dateOnly:dateOnly))
        case "toInstant":
            guard let epoch else { throw InterpreterFault.invalidProgram }
            return try makeInstant(epoch)
        case "withTimeZone":
            guard let epoch else { throw InterpreterFault.invalidProgram }
            return try makeZoned(epoch,temporalZone(a),civil.calendar)
        case "toPlainMonthDay","toPlainYearMonth":
            return try normalizedPartial(civil,monthDay:method == "toPlainMonthDay")
        case "toPlainTime": return makePlainTime(civil.time)
        case "toPlainDate": return makeCivil(TemporalCivil(day:civil.day,time:0,calendar:civil.calendar),dateOnly:true)
        case "toPlainDateTime","withPlainTime","startOfDay":
            let time = try method == "startOfDay" ? 0 : method == "toPlainDateTime" && zoned ? civil.time : a.same(.undefined) ? 0 : toPlainTime(a)
            let date = try checkedCivil(Double(civil.day),time:time,calendar:civil.calendar,dateOnly:false)
            if let zone,method != "toPlainDateTime" { return try makeZoned(resolveCivil(date,zone:zone,startOfDay:method == "startOfDay" || a.same(.undefined)),zone,civil.calendar) }
            return makeCivil(date,dateOnly:false)
        case "withCalendar":
            guard !a.same(.undefined) else { throw typeError("calendar is required") }
            let c = try calendarID(a)
            if let epoch,let zone { return makeZoned(epoch,zone,c) }
            return makeCivil(TemporalCivil(day:civil.day,time:civil.time,calendar:c),dateOnly:dateOnly)
        case "toZonedDateTime":
            let z: String, date: TemporalCivil, disambiguation: String
            if dateOnly {
                let objZone = try objectID(a) != nil ? property(a,Units("timeZone".utf16)) : .undefined
                z = try temporalZone(objZone.same(.undefined) ? a : objZone)
                let t = try objZone.same(.undefined) ? .undefined : property(a,Units("plainTime".utf16))
                if t.same(.undefined) {
                    let start = TemporalCivil(day:civil.day,time:0,calendar:civil.calendar)
                    return try makeZoned(resolveCivil(start,zone:z,startOfDay:true),z,civil.calendar)
                }
                date = try TemporalCivil(day:civil.day,time:toPlainTime(t),calendar:civil.calendar)
                disambiguation = "compatible"
            } else {
                z = try temporalZone(a); date = civil
                disambiguation = try dateChoice(temporalOptions(b),"disambiguation",allowed:["earlier","later","compatible","reject"],fallback:"compatible")
            }
            return try makeZoned(resolveCivil(date,zone:z,disambiguation:disambiguation),z,civil.calendar)
        case "with":
            guard let id = objectID(a) else { throw typeError("argument must be an object") }
            switch heap[id].temporal?.value {
            case .civil,.zoned,.plainTime,.partial: throw typeError("argument object must not have calendar or timeZone property")
            default: break
            }
            for key in ["calendar","timeZone"] where try !property(a,Units(key.utf16)).same(.undefined) { throw typeError("argument object must not have " + key + " property") }
            if let epoch,let zone {
                let bag = try prepareCivilFields(a,base:civil,dateOnly:false,includeOffset:true)
                let (disambiguation,policy,constrain) = try zoneOptions(b,defaultOffset:"prefer")
                let date = try resolveCivilFields(bag,partial:true,dateOnly:false,constrain:constrain)
                let offset: Int
                if let n = try parseTemporalOffset(bag.offset) { offset = n }
                else {
                    let (s,_) = try TemporalScale.split(epoch,by:TemporalScale.second)
                    offset = try DateHost.zoneOffset(zone,at:TemporalScale.number(s))*1_000_000_000
                }
                return try makeZoned(resolveCivil(date,zone:zone,disambiguation:disambiguation,offset:offset,policy:policy),zone,civil.calendar)
            }
            return try makeCivil(civilFromBag(a,base:civil,dateOnly:dateOnly,options:b),dateOnly:dateOnly)
        case "add","subtract":
            let d = try durationInput(a), fields = method == "subtract" ? d.map { -$0 } : d
            let constrain = try constrainTime(b)
            if let epoch,let zone {
                var dates = fields, clock = fields
                for i in 0..<4 { clock[i] = 0 }
                for i in 4..<10 { dates[i] = 0 }
                let mid = try dates[..<4].allSatisfy({ $0 == 0 }) ? epoch : resolveCivil(shiftedDate(civil,duration:dates,dateOnly:false,constrain:constrain),zone:zone)
                return try makeZoned(checkedEpoch(mid.adding(durationNanoseconds(clock))),zone,civil.calendar)
            }
            return try makeCivil(shiftedDate(civil,duration:fields,dateOnly:dateOnly,constrain:constrain),dateOnly:dateOnly)
        case "round":
            guard !a.same(.undefined) else { throw typeError("options are required") }
            let rounding = try timeRounding(a,plainTime:true,allowDay:true)
            if let epoch,let zone,rounding.quantum == 1 {
                return makeZoned(epoch,zone,civil.calendar)
            }
            if let epoch,let zone,rounding.unit == 3 {
                let start = try resolveCivil(TemporalCivil(day:civil.day,time:0,calendar:civil.calendar),zone:zone,startOfDay:true)
                let next = try resolveCivil(TemporalCivil(day:civil.day+1,time:0,calendar:civil.calendar),zone:zone,startOfDay:true)
                let length = try next.adding(start.negated)
                guard length > .zero, epoch >= start else { throw rangeError("invalid day length") }
                // A backwards transition across midnight can place a later
                // occurrence of today's wall time after tomorrow's first instant.
                let elapsed = try min(epoch,next.adding(BigInteger.one.negated)).adding(start.negated)
                let delta = try roundNanoseconds(elapsed,quantum:TemporalScale.number(length),mode:rounding.mode,signed:false)
                return try makeZoned(checkedEpoch(start.adding(delta)),zone,civil.calendar)
            }
            let value = try roundedWallTime(civil.time,unit:rounding.unit,quantum:rounding.quantum,mode:rounding.mode)
            let local = try checkedCivil(Double(civil.day + value / PlainClock.day),time:value % PlainClock.day,calendar:civil.calendar,dateOnly:false)
            if let epoch,let zone {
                let (s,_) = try TemporalScale.split(epoch,by:TemporalScale.second)
                let offset = try DateHost.zoneOffset(zone,at:TemporalScale.number(s))
                return try makeZoned(resolveCivil(local,zone:zone,offset:offset*1_000_000_000,policy:"prefer"),zone,civil.calendar)
            }
            return makeCivil(local,dateOnly:false)
        case "since","until":
            let other: TemporalCivil, last: BigInteger, finishZone: String?
            if zoned {
                let (n,z,c) = try toZoned(a)
                other = try localCivil(n,zone:z,calendar:c); last = n; finishZone = z
            } else {
                other = try toCivil(a,dateOnly:dateOnly); last = try other.coordinate(); finishZone = nil
            }
            guard civil.calendar == other.calendar else { throw rangeError("calendars must match") }
            let opts = try differenceOptions(b,defaultLargest:zoned ? 4 : 3,minimum:0,dateOnly:dateOnly)
            let start = try epoch ?? civil.coordinate()
            if opts.largest >= 4 {
                let delta = try last.adding(start.negated)
                return try elapsedDuration(method == "since" ? delta.negated : delta,options:opts)
            }
            if let zone,let finishZone, !sameZone(zone,finishZone) { throw rangeError("time zones must match when comparing calendar units") }
            return try calendarDifference(from:civil,to:other,start:start,finish:last,zone:zone,since:method == "since",options:opts)
        case "getTimeZoneTransition":
            guard let epoch,let zone else { throw InterpreterFault.invalidProgram }
            let direction: Value
            if case .string = a { direction = a }
            else {
                guard objectID(a) != nil else { throw typeError("a direction is required") }
                direction = try property(a,Units("direction".utf16))
            }
            guard !direction.same(.undefined) else { throw rangeError("a direction is required") }
            let text = try textValue(direction), forward = text == Units("next".utf16)
            guard forward || text == Units("previous".utf16) else { throw rangeError("invalid transition direction") }
            let (sec,sub) = try TemporalScale.split(epoch,by:TemporalScale.second)
            guard let t = DateHost.transition(zone,second:TemporalScale.number(sec),fraction:!sub.isZero,forward:forward) else { return .null }
            let ns = try BigInteger.from(t).times(TemporalScale.second)
            return ns.magnitude <= TemporalScale.limit ? makeZoned(ns,zone,civil.calendar) : .null
        case "toJSON","toString":
            return try .string(Units(civilString(civil,dateOnly:dateOnly,zone:zone,epoch:epoch,options:method == "toJSON" ? .undefined : a).utf16))
        case "toLocaleString":
            if let epoch,let zone {
                let object = try intlService(.dateTime,name:IntlKind.dateTime.rawValue,receiver:.undefined,args:args,construct:true,dateDefaults:"zoned",dateZone:zone)
                guard let id = objectID(object),let service = heap[id].intlService else { throw InterpreterFault.invalidProgram }
                try validateFormatCalendar(civil.calendar,service:service,isoAllowed:true)
                let (ms,_) = try TemporalScale.split(epoch,by:TemporalScale.millisecond)
                return try dateOutput(service,start:.number(TemporalScale.number(ms)),end:nil,parts:false)
            }
            let serviceObject = try intlService(.dateTime,name:IntlKind.dateTime.rawValue,receiver:.undefined,args:args,construct:true,dateDefaults:dateOnly ? "civilDate" : "civilDateTime")
            guard let id = objectID(serviceObject), let service = heap[id].intlService else { throw InterpreterFault.invalidProgram }
            return try dateOutput(service,start:receiver,end:nil,parts:false)
        default: throw InterpreterFault.invalidProgram
        }
    }
}

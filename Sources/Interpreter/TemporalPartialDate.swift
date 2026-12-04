extension JavaScriptRealm {
    func yearMonthFields(_ fields: [Double], calendar: String, constrain: Bool) throws -> TemporalCivil {
        let year = fields[0], month = min(12,max(1,fields[1]))
        guard (-271821...275760).contains(year), year != -271821 || month >= 4, year != 275760 || month <= 9,
              constrain || month == fields[1] else { throw rangeError("year-month is out of range") }
        let day = min(TemporalCivil.monthLength(year,month),max(1,fields[2]))
        guard constrain || day == fields[2] else { throw rangeError("day is out of range") }
        return TemporalCivil(day:Int(TemporalCivil.days(year,month,day)),time:0,calendar:calendar)
    }

    private func referenceDate(_ fields: [Double], monthDay: Bool, calendar: String, constrain: Bool) throws -> TemporalCivil {
        if !monthDay { return try yearMonthFields(fields,calendar:calendar,constrain:constrain) }
        // Gregorian leap years repeat every 400 years, even outside the instant range.
        let year = 2000 + fields[0].truncatingRemainder(dividingBy:400)
        let valid = try civilFields([year,fields[1],fields[2]],time:0,calendar:calendar,dateOnly:true,constrain:constrain)
        let date = valid.fields
        return try civilFields([1972,date[1],date[2]],time:0,calendar:calendar,dateOnly:true,constrain:false)
    }

    private func partialObject(_ date: TemporalCivil, monthDay: Bool) -> Value {
        temporalObject(.partial(date,monthDay:monthDay),prototype:prototypes[monthDay ? "Temporal.PlainMonthDay" : "Temporal.PlainYearMonth"])
    }

    func normalizedPartial(_ date: TemporalCivil, monthDay: Bool) throws -> Value {
        try partialObject(normalizedPartialDate(date, monthDay:monthDay),monthDay:monthDay)
    }

    private func normalizedPartialDate(_ date: TemporalCivil, monthDay: Bool) throws -> TemporalCivil {
        if let cal = RegionalCalendar(date.calendar) {
            guard let f = cal.fields(on:date.day) else { throw rangeError("calendar date is out of range") }
            if monthDay {
                return try referenceMonthDay(calendar:date.calendar,code:Double(f.code),day:Double(f.day),constrain:true)
            }
            return try checkedCivil(Double(date.day-f.day+1),time:0,calendar:date.calendar,dateOnly:true)
        }
        guard RegionalCalendar.gregorianMonths(date.calendar) else { throw Problem.unsupported("reference date for " + date.calendar) }
        var fields = date.fields
        if monthDay { fields[0] = 1972 } else { fields[2] = 1 }
        return try referenceDate(fields,monthDay:monthDay,calendar:date.calendar,constrain:false)
    }

    private func partialInput(_ input: Value, monthDay: Bool, over base: TemporalCivil? = nil, options: Value = .undefined) throws -> TemporalCivil {
        var result: TemporalCivil
        if let id = objectID(input) {
            if base == nil, case .partial(let date,let md) = heap[id].temporal?.value, md == monthDay {
                _ = try constrainTime(options)
                return date
            }
            let calendar = try base?.calendar ?? calendarID(property(input,Units("calendar".utf16)))
            if calendar != "iso8601" {
                var bag = try prepareCivilFields(input,base:base,dateOnly:true,yearMonth:!monthDay,calendarHint:calendar)
                let constrain = try constrainTime(options)
                if !monthDay { bag.date[2] = 1; bag.supplied.insert("day") }
                if monthDay, base != nil, bag.supplied.contains("month"), !bag.supplied.contains("monthCode"),
                   !bag.supplied.contains("year"), bag.eraYear == nil { throw typeError("year or monthCode is required") }
                if monthDay, base == nil, !bag.supplied.contains("year"), bag.era == nil, bag.eraYear == nil {
                    guard let code = bag.monthCode else { throw typeError("year or monthCode is required") }
                    guard bag.supplied.contains("day") else { throw typeError("day property must be present") }
                    let date = try referenceMonthDay(calendar:calendar,code:code,day:bag.date[2],constrain:constrain)
                    if bag.supplied.contains("month") {
                        let month = try civilGetter("month",date)
                        guard month.same(.number(bag.date[1])) else { throw rangeError("month and monthCode must agree") }
                    }
                    return date
                }
                let date = try regionalDate(bag,partial:base != nil,dateOnly:true,constrain:constrain,yearMonth:!monthDay)
                return try monthDay ? normalizedPartialDate(date,monthDay:true) : date
            }
            var fields = base?.fields ?? [1972,0,1], seen = Set<String>()
            var code: Double?
            for key in monthDay ? ["day","month","monthCode","year"] : ["month","monthCode","year"] {
                let value = try property(input,Units(key.utf16))
                if value.same(.undefined) { continue }
                seen.insert(key)
                if key == "monthCode" {
                    code = try temporalMonthCode(value)
                } else {
                    let n = try timeInteger(value,property:true)
                    guard key == "year" || n >= 1 else { throw rangeError(key + " must be positive") }
                    fields[key == "month" ? 1 : key == "year" ? 0 : 2] = n
                }
            }
            let constrain = try constrainTime(options)
            guard !seen.isEmpty, base != nil || (seen.contains("month") || code != nil) && seen.contains(monthDay ? "day" : "year") else { throw typeError("missing required date fields") }
            if let code {
                guard (1...12).contains(code) else { throw rangeError("invalid monthCode for calendar") }
                if seen.contains("month") && fields[1] != code { throw rangeError("month and monthCode must agree") }
                fields[1] = code
            }
            result = try referenceDate(fields,monthDay:monthDay,calendar:calendar,constrain:constrain)
        } else {
            guard case .string(let text) = input else { throw typeError("expected a date string or object") }
            var parser = InstantStringParser(text)
            var parsed = parser.civilDateTime()
            if parsed == nil {
                parsed = parser.partialDate(monthDay:monthDay)
                guard parsed?.calendar.lowercased() == "iso8601" else { throw rangeError("invalid partial date string") }
            }
            guard let parsed else { throw rangeError("invalid partial date string") }
            let calendar = try calendarID(.string(Units(parsed.calendar.utf16)),identifierOnly:true)
            _ = try constrainTime(options)
            if calendar != "iso8601" {
                let date = try civilFields(parsed.fields,time:0,calendar:calendar,dateOnly:true,constrain:false)
                return try normalizedPartialDate(date,monthDay:monthDay)
            }
            result = try referenceDate(parsed.fields,monthDay:monthDay,calendar:calendar,constrain:false)
        }
        return try normalizedPartialDate(result,monthDay:monthDay)
    }

    func partialDateMethod(_ name: String,_ receiver: Value,_ args: [Value]) throws -> Value {
        let monthDay = name.hasPrefix("Temporal.PlainMonthDay.")
        let a = args.first ?? .undefined, b = args.count > 1 ? args[1] : .undefined
        let method = String(name.split(separator:".").last ?? "")
        if method == "from" { return try partialObject(partialInput(a,monthDay:monthDay,options:b),monthDay:monthDay) }
        if method == "compare" {
            let x = try partialInput(a,monthDay:false), y = try partialInput(b,monthDay:false)
            return .number(x.day == y.day ? 0 : x.day < y.day ? -1 : 1)
        }
        if method == "valueOf" { throw typeError("implicit conversion of a Temporal partial date is not permitted") }
        guard let id = objectID(receiver), case .partial(let date,let md) = heap[id].temporal?.value, md == monthDay else { throw typeError("Invalid receiver for " + name) }
        if method.hasPrefix("get ") { return try civilGetter(String(method.dropFirst(4)),date) }
        switch method {
        case "equals": return try .bool(date == partialInput(a,monthDay:monthDay))
        case "with":
            guard let id = objectID(a) else { throw typeError("expected an object") }
            switch heap[id].temporal?.value {
            case .partial,.civil,.zoned,.plainTime: throw typeError("argument object must not have calendar or timeZone property")
            default: break
            }
            for key in ["calendar","timeZone"] where try !property(a,Units(key.utf16)).same(.undefined) { throw typeError("argument object must not have " + key + " property") }
            return try partialObject(partialInput(a,monthDay:monthDay,over:date,options:b),monthDay:monthDay)
        case "toPlainDate":
            guard objectID(a) != nil else { throw typeError("expected an object") }
            if date.calendar != "iso8601" {
                let iso = date.fields
                let f = RegionalCalendar(date.calendar)?.fields(on:date.day)
                var bag = CivilFields(calendar:date.calendar,date:[f.map { Double($0.year) } ?? iso[0],0,
                                                                    f.map { Double($0.day) } ?? iso[2]],
                                      clock:Array(repeating:0,count:6))
                bag.monthCode = f.map { Double($0.code) } ?? iso[1]
                bag.supplied = ["monthCode"]
                if monthDay {
                    bag.supplied.insert("day")
                    let keys = calendarHasEra(date.calendar) ? ["era","eraYear","year"] : ["year"]
                    for key in keys {
                        let v = try property(a,Units(key.utf16))
                        if v.same(.undefined) { continue }
                        bag.supplied.insert(key)
                        switch key {
                        case "era":
                            guard case .string(let name) = try primitive(v,preferString:true) else { throw typeError("era must be a string") }
                            bag.era = String(decoding:name,as:UTF16.self)
                        case "eraYear": bag.eraYear = try timeInteger(v,property:true)
                        default: bag.date[0] = try timeInteger(v,property:true)
                        }
                    }
                } else {
                    let v = try property(a,Units("day".utf16))
                    guard !v.same(.undefined) else { throw typeError("day property must be present") }
                    bag.date[2] = try timeInteger(v,property:true)
                    guard bag.date[2] >= 1 else { throw rangeError("day must be positive") }
                    bag.supplied.formUnion(["year","day"])
                }
                return try makeCivil(regionalDate(bag,partial:false,dateOnly:true,constrain:true),dateOnly:true)
            }
            let value = try property(a,Units((monthDay ? "year" : "day").utf16))
            guard !value.same(.undefined) else { throw typeError("missing required date field") }
            var fields = date.fields
            fields[monthDay ? 0 : 2] = try timeInteger(value,property:true)
            guard monthDay || fields[2] >= 1 else { throw rangeError("day must be positive") }
            return try makeCivil(civilFields(fields,time:0,calendar:date.calendar,dateOnly:true,constrain:true),dateOnly:true)
        case "add","subtract":
            let fields = try durationInput(a)
            let constrain = try constrainTime(b)
            guard fields.dropFirst(2).allSatisfy({ $0 == 0 }) else { throw rangeError("year-month arithmetic accepts only years and months") }
            let sign = method == "subtract" ? -1.0 : 1.0
            if !RegionalCalendar.gregorianMonths(date.calendar) {
                let shifted = try shiftedRegionalDay(date,years:sign*fields[0],months:sign*fields[1],constrain:constrain)
                return try partialObject(checkedCivil(Double(shifted),time:0,calendar:date.calendar,dateOnly:true),monthDay:false)
            }
            let parts = date.fields
            _ = try civilFields([parts[0],parts[1],1],time:0,calendar:date.calendar,dateOnly:true,constrain:false)
            let total = parts[1] - 1 + sign * fields[1]
            let month = (total.truncatingRemainder(dividingBy:12) + 12).truncatingRemainder(dividingBy:12) + 1
            let year = parts[0] + sign * fields[0] + (total / 12).rounded(.down)
            guard RegionalCalendar.gregorianMonths(date.calendar) else { throw Problem.unsupported("year-month arithmetic for " + date.calendar) }
            return try partialObject(yearMonthFields([year,month,1],calendar:date.calendar,constrain:false),monthDay:false)
        case "since","until":
            let other = try partialInput(a,monthDay:false)
            guard date.calendar == other.calendar else { throw rangeError("calendars must match") }
            let opts = try temporalOptions(b)
            let largest = try unit(opts,"largestUnit",default:nil,minimum:0)
            let step = try increment(opts), mode = try roundingMode(opts,default:"trunc")
            let smallest = try unit(opts,"smallestUnit",default:1,minimum:0) ?? 1
            let biggest = largest ?? 0
            guard biggest <= smallest, smallest <= 1 else { throw rangeError("invalid year-month units") }
            if date == other {
                return temporalObject(.duration([Double](repeating:0,count:10)),prototype:prototypes["Temporal.Duration"])
            }
            // The reference day can lie in the middle of a different ISO month.
            let start = try normalizedPartialDate(date,monthDay:false)
            let end = try normalizedPartialDate(other,monthDay:false)
            // A YearMonth may extend beyond the PlainDate range. Difference
            // converts the first day of each calendar month to a PlainDate.
            _ = try checkedCivil(Double(start.day),time:0,calendar:start.calendar,dateOnly:true)
            _ = try checkedCivil(Double(end.day),time:0,calendar:end.calendar,dateOnly:true)
            let settings = DifferenceOptions(largest:biggest,smallest:smallest,step:step,mode:mode)
            return try calendarDifference(from:start,to:end,start:start.coordinate(),finish:end.coordinate(),zone:nil,since:method == "since",options:settings)
        case "toString","toJSON":
            let opts = try temporalOptions(method == "toJSON" ? .undefined : a)
            let display = try dateChoice(opts,"calendarName",allowed:["auto","always","critical","never"],fallback:"auto")
            let iso = try JSCalendar.format(Double(date.day)*JSCalendar.day,"toISOString").prefix { $0 != "T" }
            var text = String(iso)
            if date.calendar == "iso8601" && (display == "auto" || display == "never") {
                text = monthDay ? String(iso.suffix(5)) : String(iso.dropLast(3))
            }
            if display != "never", display != "auto" || date.calendar != "iso8601" { text += (display == "critical" ? "[!" : "[") + "u-ca=" + date.calendar + "]" }
            return .string(Units(text.utf16))
        case "toLocaleString":
            let object = try intlService(.dateTime,name:IntlKind.dateTime.rawValue,receiver:.undefined,args:args,construct:true,dateDefaults:monthDay ? "monthDay" : "yearMonth")
            guard let id = objectID(object), let service = heap[id].intlService else { throw InterpreterFault.invalidProgram }
            return try dateOutput(service,start:receiver,end:nil,parts:false)
        default: throw InterpreterFault.invalidProgram
        }
    }
}

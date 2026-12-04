enum JSCalendar {
    static let limit = 8_640_000_000_000_000.0
    static let day = 86_400_000.0
    static let months = ["Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"]
    static let weekdays = ["Sun","Mon","Tue","Wed","Thu","Fri","Sat"]
    static func clip(_ t: Double) -> Double {
        abs(t) <= limit ? t.rounded(.towardZero) + 0 : .nan
    }

    // Number of days preceding March 1 of year zero through the given civil date.
    static func make(_ fields: [Double]) -> Double {
        let f = fields.map { $0.rounded(.towardZero) }
        guard f.allSatisfy(\.isFinite) else { return .nan }
        let cycles = (f[1] / 12).rounded(.down)
        let month = f[1].truncatingRemainder(dividingBy: 12)
        let m = month < 0 ? month + 12 : month
        let y = f[0] + cycles - (m < 2 ? 1 : 0)
        let era = (y / 400).rounded(.down), year = y - era * 400
        let monthDays = ((153 * (m < 2 ? m + 10 : m - 2) + 2) / 5).rounded(.down)
        let days = era * 146097 + year * 365 + (year / 4).rounded(.down) - (year / 100).rounded(.down) + monthDays + f[2] - 1 - 719468
        let time = ((f[3] * 3_600_000 + f[4] * 60_000) + f[5] * 1000) + f[6]
        return days * day + time
    }

    static func parts(_ t: Double) -> (fields: [Double], weekday: Int) {
        let days = Int((t / day).rounded(.down))
        let z = days + 719468, era = (z >= 0 ? z : z - 146096) / 146097
        let d = z - era * 146097
        let y = (d - d / 1460 + d / 36524 - d / 146096) / 365
        let ordinal = d - (365 * y + y / 4 - y / 100), marchMonth = (5 * ordinal + 2) / 153
        let month = marchMonth + (marchMonth < 10 ? 2 : -10)
        let date = ordinal - (153 * marchMonth + 2) / 5 + 1
        let clock = Int(t - Double(days) * day)
        let weekday = (days + 4) % 7
        let fields = [era * 400 + y + (month < 2 ? 1 : 0), month, date, clock / 3600000,
                      clock / 60000 % 60, clock / 1000 % 60, clock % 1000]
        return (fields.map(Double.init), weekday < 0 ? weekday + 7 : weekday)
    }

    static func format(_ t: Double, _ method: String) throws -> String {
        guard t.isFinite else {
            if method == "toISOString" { throw Problem.js("RangeError") }
            return "Invalid Date"
        }
        let utc = method == "toISOString" || method == "toUTCString"
        let offset = utc ? 0 : DateHost.offset(t)
        let (components, weekday) = parts(t + Double(offset * 1000))
        let f = components.map(Int.init)
        func digits(_ n: Int, _ width: Int = 2) -> String {
            let text = String(abs(n))
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        let year = (f[0] < 0 ? "-" : "") + digits(f[0], 4)
        let clock = digits(f[3]) + ":" + digits(f[4]) + ":" + digits(f[5])
        if method == "toISOString" {
            let y = (0...9999).contains(f[0]) ? year : (f[0] < 0 ? "-" : "+") + digits(f[0], 6)
            return y + "-" + digits(f[1] + 1) + "-" + digits(f[2]) + "T" + clock + "." + digits(f[6], 3) + "Z"
        }
        let dayName = weekdays[weekday], month = months[f[1]]
        if utc { return dayName + ", " + digits(f[2]) + " " + month + " " + year + " " + clock + " GMT" }
        let date = dayName + " " + month + " " + digits(f[2]) + " " + year
        if method == "toDateString" { return date }
        let time = clock + " GMT" + (offset < 0 ? "-" : "+") + digits(abs(offset) / 3600) + digits(abs(offset) / 60 % 60) + " (" + DateHost.zoneName(t) + ")"
        return method == "toTimeString" ? time : date + " " + time
    }

    static func parse(_ text: Units) -> Double {
        let time = parseISO(text)
        if time.isFinite { return time }
        var parser = LegacyDateParser(text: text)
        return parser.parse()
    }

    private static func parseISO(_ text: Units) -> Double {
        var i = 0
        func eat(_ c: UInt16) -> Bool {
            guard i < text.count && text[i] == c else { return false }; i += 1; return true
        }
        func digits(_ n: Int) -> Int? {
            var v = 0
            for _ in 0..<n {
                guard i < text.count && (48...57).contains(text[i]) else { return nil }
                v = v * 10 + Int(text[i] - 48); i += 1
            }
            return v
        }
        while i < text.count && (text[i] == 32 || (9...13).contains(text[i])) { i += 1 }
        let negativeYear = eat(45)
        if !negativeYear { _ = eat(43) }
        let start = i
        var year = 0
        while let digit = digits(1) {
            year = year * 10 + digit
            if year > 275_761 { return .nan }
        }
        guard i != start, !(negativeYear && year == 0) else { return .nan }
        var shortDateField = false
        func dateField() -> Int? {
            guard let first = digits(1) else { return nil }
            if let second = digits(1) { return first * 10 + second }
            shortDateField = true
            return first
        }
        var f: [Double] = [Double(negativeYear ? -year : year), 0, 1, 0, 0, 0, 0]
        if eat(45) {
            guard let m = dateField(), (1...12).contains(m) else { return .nan }; f[1] = Double(m - 1)
            if eat(45) {
                guard let d = dateField(), d > 0, Double(d) <= TemporalCivil.monthLength(f[0],Double(m)) else { return .nan }
                f[2] = Double(d)
            }
        }
        let isoTime = eat(84) || eat(116)
        if isoTime && shortDateField { return .nan }
        let hasTime = isoTime || eat(32)
        func field() -> Int? {
            guard let first = digits(1) else { return nil }
            if let second = digits(1) { return first * 10 + second }
            return isoTime ? nil : first
        }
        var fraction = 0.0
        if hasTime {
            guard let h = field(), h <= 24, eat(58), let m = field(), m <= 59 else { return .nan }
            f[3] = Double(h); f[4] = Double(m)
            if eat(58) {
                guard let s = field(), s <= 60 else { return .nan }; f[5] = Double(s)
                if eat(46) {
                    let start = i
                    var place = 100.0
                    while let digit = digits(1) {
                        fraction += Double(digit) * place
                        place /= 10
                    }
                    if i == start { return .nan }
                    if s == 60 { fraction = 0 }
                }
            }
            if h == 24 && (f[4] != 0 || f[5] != 0) { return .nan }
        }
        let time = make(f) + fraction
        let utc = hasTime && eat(90)
        if !utc && hasTime && i < text.count {
            let negative = eat(45)
            guard negative || eat(43), let h = digits(2), h <= 23 else { return .nan }
            let colon = eat(58)
            let minute = !isoTime && !colon && i == text.count ? 0 : digits(2)
            guard let m = minute, m <= 59, i == text.count else { return .nan }
            return clip(time + Double((negative ? 1 : -1) * (h * 60 + m) * 60000))
        }
        guard i == text.count else { return .nan }
        return clip(shortDateField || hasTime && !utc ? DateHost.utc(time) : time)
    }
}

private let dateFields = ["FullYear", "Month", "Date", "Hours", "Minutes", "Seconds", "Milliseconds"]

func dateArity(_ name: String) -> Int {
    if name == "Date" || name == "Date.UTC" { return 7 }
    let method = String(name.split(separator: ".").last ?? "")
    if method.hasPrefix("set") {
        if method.hasSuffix("FullYear") || method.hasSuffix("Minutes") { return 3 }
        if method.hasSuffix("Hours") { return 4 }
        if method.hasSuffix("Month") || method.hasSuffix("Seconds") { return 2 }
        return 1
    }
    return ["parse", "toJSON", "toPrimitive]"].contains(method) ? 1 : 0
}

extension JavaScriptRealm {
    func installDates() {
        let proto = installPrototype("Date", parent: prototypes["Object"])
        var methods = ["valueOf","getTime","setTime","getTimezoneOffset","getYear","setYear","toUTCString","toISOString","toJSON","toString","toDateString","toTimeString","toLocaleString","toLocaleTimeString","toLocaleDateString"]
        for prefix in ["get", "getUTC", "set", "setUTC"] { methods += dateFields.map { prefix + $0 } }
        methods += ["getDay", "getUTCDay"]
        for method in methods { heap[proto].hidden(method, builtin("Date.prototype." + method)) }
        heap[proto].hidden("toGMTString", builtin("Date.prototype.toUTCString"))
        let primitive = PropertyKey.symbol(.wellKnown("toPrimitive"))
        heap[proto].set(primitive, builtin("Date.prototype.[Symbol.toPrimitive]"))
        heap[proto].readOnly.insert(primitive); heap[proto].nonEnumerable.insert(primitive)
        if let ctor = objectID(builtin("Date")) {
            for method in ["UTC", "parse", "now"] { heap[ctor].hidden(method, builtin("Date." + method)) }
        }
    }

    func dateMethod(_ name: String, _ receiver: Value, _ args: [Value], construct: Bool) throws -> Value {
        let a = args.first ?? .undefined
        if name == "Date.now" { return .number(DateHost.now) }
        if name == "Date.parse" { return try .number(JSCalendar.parse(textValue(a))) }
        if name == "Date" || name == "Date.UTC" {
            if name == "Date" && !construct { return try .string(Units(JSCalendar.format(DateHost.now, "toString").utf16)) }
            let time: Double
            if name == "Date" && args.isEmpty { time = DateHost.now }
            else if name == "Date" && args.count == 1 {
                if let id = objectID(a), let value = heap[id].dateValue { time = value }
                else {
                    let value = try primitive(a, defaultHint: true)
                    if case .string(let text) = value { time = JSCalendar.parse(text) }
                    else { time = try value.numeric() }
                }
            } else {
                var f: [Double] = [.nan,0,1,0,0,0,0]
                for i in args.indices.prefix(7) { f[i] = try numberValue(args[i]).rounded(.towardZero) }
                if (0...99).contains(f[0]) { f[0] += 1900 }
                let raw = JSCalendar.make(f)
                time = name == "Date.UTC" ? raw : DateHost.utc(raw)
            }
            let clipped = JSCalendar.clip(time)
            return name == "Date.UTC" ? .number(clipped) : allocate(HeapObject(dateValue: clipped, prototype: prototypes["Date"]))
        }
        if name == "Date.prototype.[Symbol.toPrimitive]" {
            guard objectID(receiver) != nil, case .string(let hint) = a else { throw Problem.js("TypeError") }
            if hint == Units("number".utf16) { return try ordinaryPrimitive(receiver, preferString: false) }
            guard hint == Units("string".utf16) || hint == Units("default".utf16) else { throw Problem.js("TypeError") }
            return try ordinaryPrimitive(receiver, preferString: true)
        }
        let method = String(name.dropFirst("Date.prototype.".count))
        if method == "toJSON" {
            let obj = try requireObject(receiver)
            if case .number(let n) = try primitive(obj), !n.isFinite { return .null }
            return try invokeCallback(property(obj, Units("toISOString".utf16)), receiver: obj, arguments: [])
        }
        guard let id = objectID(receiver), let old = heap[id].dateValue else { throw Problem.js("TypeError") }
        if method == "valueOf" || method == "getTime" { return .number(old) }
        if method.hasPrefix("toLocale") {
            guard old.isFinite else { return .string(Units("Invalid Date".utf16)) }
            let kind = method == "toLocaleDateString" ? "onlyDate" : method == "toLocaleTimeString" ? "onlyTime" : "all"
            let obj = try intlService(.dateTime, name: IntlKind.dateTime.rawValue, receiver: .undefined,
                                      args: args, construct: true, dateDefaults: kind)
            guard let id = objectID(obj), let service = heap[id].intlService else { throw InterpreterFault.invalidProgram }
            return try dateOutput(service, start: .number(old), end: nil, parts: false)
        }
        if method.hasPrefix("to") { return try .string(Units(JSCalendar.format(old, method).utf16)) }
        let utc = method.contains("UTC")
        if method.hasPrefix("get") {
            guard old.isFinite else { return .number(.nan) }
            let offset = utc ? 0 : DateHost.offset(old)
            if method == "getTimezoneOffset" { return .number(Double(-offset) / 60) }
            let (f, day) = JSCalendar.parts(old + Double(offset * 1000))
            let field = String(method.dropFirst(utc ? 6 : 3))
            if field == "Day" { return .number(Double(day)) }
            if field == "Year" { return .number(f[0] - 1900) }
            guard let index = dateFields.firstIndex(of: field) else { throw InterpreterFault.invalidProgram }
            return .number(f[index])
        }
        let numbers = try (args.isEmpty ? [.undefined] : Array(args.prefix(dateArity(name)))).map(numberValue)
        var result = Double.nan
        if method == "setTime" { result = JSCalendar.clip(numbers[0]) }
        else if old.isFinite || method.hasSuffix("FullYear") || method == "setYear" {
            let local = old.isFinite ? old + (utc ? 0 : Double(DateHost.offset(old) * 1000)) : 0
            var f = JSCalendar.parts(local).fields
            let field = String(method.dropFirst(utc ? 6 : 3))
            guard let i = field == "Year" ? 0 : dateFields.firstIndex(of: field) else { throw InterpreterFault.invalidProgram }
            for (j, n) in numbers.enumerated() { f[i+j] = n }
            if field == "Year" && (0...99).contains(f[0].rounded(.towardZero)) { f[0] = f[0].rounded(.towardZero) + 1900 }
            let raw = JSCalendar.make(f)
            result = JSCalendar.clip(utc ? raw : DateHost.utc(raw))
        }
        else { return .number(.nan) }
        heap[id].dateValue = result
        return .number(result)
    }
}

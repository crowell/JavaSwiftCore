import Foundation

// The clock, time-zone database and locale patterns belong to the host.
enum DateHost {
    static func transition(_ zone: String, second: Double, fraction: Bool, forward: Bool) -> Double? {
        guard zone.first != "+", zone.first != "-", let tz = TimeZone(identifier:zone) else { return nil }
        func next(_ t: Double) -> Double? {
            var instant = Date(timeIntervalSince1970:t)
            while let change = tz.nextDaylightSavingTimeTransition(after:instant), change > instant {
                if tz.secondsFromGMT(for:change.addingTimeInterval(-1)) != tz.secondsFromGMT(for:change) {
                    return change.timeIntervalSince1970
                }
                instant = change
            }
            return nil
        }
        if forward { return next(second) }
        // Transition instants are whole seconds. A transition in the same
        // second precedes a positive subsecond fraction.
        let end = fraction ? second : second - 1
        var span = 366.0 * 86400, start = end - span
        let earliest = -JSCalendar.limit / 1000
        while start > earliest && (next(start).map { $0 > end } ?? true) {
            span *= 2; start = end - span
        }
        guard var best = next(max(earliest,start)), best <= end else { return nil }
        var hi = end
        while hi - best > 1 {
            let mid = best + ((hi-best)/2).rounded(.down)
            if let t = next(mid), t <= end && t > best { best = t; hi = end }
            else { hi = mid }
        }
        return best
    }

    static func zoneOffset(_ name: String, at seconds: Double) throws -> Int {
        if name.first == "+" || name.first == "-" {
            let parts = name.dropFirst().split(separator:":")
            guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) else { throw Problem.js("RangeError") }
            return (name.first == "-" ? -1 : 1) * (h * 3600 + m * 60)
        }
        guard let tz = TimeZone(identifier:name) else { throw Problem.js("RangeError") }
        return tz.secondsFromGMT(for:Date(timeIntervalSince1970:seconds))
    }

    static var secondsSinceEpoch: Double { Date().timeIntervalSince1970 }
    static var now: Double { (secondsSinceEpoch * 1000).rounded(.down) }

    struct ZoneSnapshot {
        private let zone = TimeZone.current
        var current: Bool { zone == TimeZone.current }
    }

    struct OffsetCache {
        private var zone = TimeZone.current
        private var offsets: [Double:Int] = [:]

        mutating func seconds(at time: Double) -> Int {
            let current = TimeZone.current
            if current != zone { zone = current; offsets.removeAll(keepingCapacity:true) }
            if let seconds = offsets[time] { return seconds }
            let seconds = current.secondsFromGMT(for:Date(timeIntervalSince1970:time / 1000))
            if offsets.count == 256 { offsets.removeAll(keepingCapacity:true) }
            offsets[time] = seconds
            return seconds
        }
    }

    static func offset(_ utc: Double) -> Int {
        TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: utc / 1000))
    }

    static func utc(_ local: Double) -> Double {
        guard abs(local) <= JSCalendar.limit + 86_400_000 else { return .nan }
        let before = offset(local - 86_400_000), after = offset(local + 86_400_000)
        let earlier = local - Double(before * 1000)
        if before == after || offset(earlier) == before { return earlier }
        let later = local - Double(after * 1000)
        // For a skipped wall time, use the offset before the transition.
        return offset(later) == after ? later : earlier
    }

    static func zoneName(_ utc: Double) -> String {
        let zone = TimeZone.current, date = Date(timeIntervalSince1970: utc / 1000)
        return zone.localizedName(for: zone.isDaylightSavingTime(for: date) ? .daylightSaving : .standard,
                                  locale: Locale(identifier: "en_US")) ?? zone.identifier
    }

}

// Keep UTF-16 field boundaries by applying the locale's complete date pattern in one call.
final class HostDateFormat {
    // Some system ICU releases expose additional calendars beyond the CLDR data
    // bundled here. Foundation resolves unknown identifiers to a fallback.
    static let supportedCalendars: [String] = {
        let candidates = ["bangla","gujarati","kannada","marathi","odia","tamil","telugu","vikram"]
        let available = candidates.filter { name in
            String(describing:Locale(identifier:"und@calendar="+name).calendar.identifier) == name
        }
        return Set(LocaleIdentifier.list(LocaleData.keywordValues["ca"]) + available).sorted()
    }()
    private let format = DateFormatter()
    private let intervalFormat = DateIntervalFormatter()
    private var partTypes: [String] = []
    private var shift: TimeInterval = 0
    private var makeEraFormat: ((String) -> HostDateFormat)?
    private var eraFormats: [String:HostDateFormat] = [:]
    private lazy var hybridFormat: DateFormatter? = {
        guard let copy = format.copy() as? DateFormatter else { return nil }
        copy.gregorianStartDate = nil
        return copy
    }()
    private let digits: [Unicode.Scalar]
    private(set) var fieldWidths: [String:String] = [:]

    static func zone(_ request: String?) throws -> String {
        guard let request else { return TimeZone.current.identifier }
        let bytes = Array(request.utf8)
        if let first = bytes.first, first == 43 || first == 45 {
            guard [3,5,6].contains(bytes.count), bytes.count != 6 || bytes[3] == 58 else { throw Problem.js("RangeError") }
            let digits = bytes.dropFirst().filter { $0 != 58 }
            guard digits.count == (bytes.count == 3 ? 2 : 4), digits.allSatisfy({ (48...57).contains($0) }) else { throw Problem.js("RangeError") }
            let h = Int(digits[0]-48)*10+Int(digits[1]-48), m = digits.count == 2 ? 0 : Int(digits[2]-48)*10+Int(digits[3]-48)
            guard h < 24, m < 60 else { throw Problem.js("RangeError") }
            let sign = first == 45 && h + m != 0 ? "-" : "+"
            return sign + (h < 10 ? "0" : "") + String(h) + ":" + (m < 10 ? "0" : "") + String(m)
        }
        guard bytes.allSatisfy({ $0 < 128 }), let zone = LocaleData.zoneNames[request.lowercased()] else { throw Problem.js("RangeError") }
        return zone
    }

    init(locale: String, calendar: String, system: String, zone: String, cycle: String,
         fields: [String:String], dateStyle: String?, timeStyle: String?) {
        digits = Array((LocaleData.digits[system] ?? "0123456789").unicodeScalars)
        let calendarName = ["gregory":"gregorian","ethioaa":"ethiopic-amete-alem"][calendar] ?? calendar
        let loc = Locale(identifier: locale.replacingOccurrences(of:"-",with:"_") + "@calendar=" + calendarName + ";numbers=" + system + ";hours=" + cycle)
        format.locale = loc; intervalFormat.locale = loc
        let tz: TimeZone?
        if zone.first == "+" || zone.first == "-" {
            let h = Int(zone.dropFirst().prefix(2)) ?? 0, m = Int(zone.suffix(2)) ?? 0
            let offset = (h*60+m)*60*(zone.first == "-" ? -1 : 1)
            if let fixed = TimeZone(secondsFromGMT:offset) { tz = fixed }
            else { tz = TimeZone(secondsFromGMT:0); shift = Double(offset) }
        } else { tz = TimeZone(identifier:zone == "UTC" ? "Etc/UTC" : zone) }
        format.timeZone = tz; intervalFormat.timeZone = tz
        if (calendar == "gregory" || calendar == "iso8601"), dateStyle == nil, timeStyle == nil,
           fields["era"] == nil, fields["year"] != nil {
            makeEraFormat = { width in
                var endpoint = fields
                endpoint["era"] = width
                return HostDateFormat(locale:locale,calendar:calendar,system:system,zone:zone,cycle:cycle,
                                      fields:endpoint,dateStyle:nil,timeStyle:nil)
            }
        }
        format.gregorianStartDate = Date(timeIntervalSince1970: -JSCalendar.limit / 1000)
        let styles: [String:DateFormatter.Style] = ["full":.full, "long":.long, "medium":.medium, "short":.short]
        var skeleton = ""
        let hour = ["h11":"K","h12":"h","h23":"H","h24":"k"][cycle] ?? "H"
        for (key, sym) in [("weekday","E"),("era","G"),("year","y"),("month","M"),("day","d"),("dayPeriod","B"),("hour",cycle == "h11" || cycle == "h12" ? "h" : "H"),("minute","m"),("second","s"),("fractionalSecondDigits","S"),("timeZoneName","z")] {
            guard let value = fields[key] else { continue }
            if key == "timeZoneName" {
                skeleton += ["long":"zzzz","short":"z","shortOffset":"O","longOffset":"OOOO","shortGeneric":"v","longGeneric":"vvvv"][value] ?? "z"
            } else {
                let n = ["numeric":1,"2-digit":2,"short":3,"long":4,"narrow":5][value] ?? Int(value) ?? 1
                skeleton += String(repeating:sym,count:n)
            }
        }
        if dateStyle != nil || timeStyle != nil {
            format.dateStyle = styles[dateStyle ?? ""] ?? .none
            format.timeStyle = styles[timeStyle ?? ""] ?? .none
            intervalFormat.dateStyle = DateIntervalFormatter.Style(rawValue: format.dateStyle.rawValue) ?? .none
            intervalFormat.timeStyle = DateIntervalFormatter.Style(rawValue: format.timeStyle.rawValue) ?? .none
        } else {
            format.setLocalizedDateFormatFromTemplate(skeleton)
        }

        // Date.FormatStyle requests an ICU pattern that preserves the hour
        // field length. DateFormatter's template API ignores that option.
        var numericHourWidth: Int?
        if #available(macOS 12, *), fields["hour"] == "numeric", dateStyle == nil, timeStyle == nil, let utc = TimeZone(secondsFromGMT:0) {
            let twelve = cycle == "h11" || cycle == "h12"
            let widthLocale = cycle == "h24" ? Locale(identifier:loc.identifier.replacingOccurrences(of:"hours=h24",with:"hours=h23")) : loc
            var style = Date.FormatStyle(date:nil,time:nil,locale:widthLocale,calendar:format.calendar,timeZone:utc)
                .hour(.defaultDigits(amPM:twelve ? .abbreviated : .omitted))
            if fields["minute"] != nil { style = style.minute(.twoDigits) }
            if fields["second"] != nil { style = style.second(.twoDigits) }
            let sample = Date(timeIntervalSince1970:3600).formatted(style.attributed)
            if let run = sample.runs.first(where:{ $0.dateField == .hour }) {
                numericHourWidth = sample[run.range].characters.count
            }
        }

        var marked = "", literal = "", field = "", resolvedFields = "", quoted = false
        func flushLiteral() {
            guard !literal.isEmpty else { return }
            partTypes.append("literal")
            marked += "'" + literal.replacingOccurrences(of:"'",with:"''") + "'"
            literal = ""
        }
        func flushField() {
            guard let ch = field.first else { return }
            let key: String
            var width = field.count
            switch ch {
            case "E","e","c": key = "weekday"
            case "G": key = "era"
            case "y","Y","u": key = "year"
            case "r": key = "relatedYear"
            case "U": key = "yearName"
            case "M","L": key = "month"
            case "d": key = "day"
            case "B","b","a": key = "dayPeriod"
            case "h","K","k","H":
                key = "hour"
                if fields[key] == "2-digit" { width = 2 }
                else if let numericHourWidth, (1...2).contains(numericHourWidth) { width = numericHourWidth }
                field = String(repeating: hour,count:width)
            case "m": key = "minute"
            case "s": key = "second"
            case "S": key = "fractionalSecond"
            case "z","V","v","O","X","x","Z": key = "timeZoneName"
            default: key = "unknown"
            }
            fieldWidths[key] = key == "fractionalSecond" ? String(width) : key == "timeZoneName" ? fields[key] ?? (width >= 4 ? "long" : "short") :
                ["weekday","dayPeriod","era"].contains(key) || key == "month" && width >= 3 ?
                    (width == 4 ? "long" : width == 5 ? "narrow" : "short") : (width == 2 ? "2-digit" : "numeric")
            resolvedFields += field
            partTypes.append(key); marked += field; field = ""
        }
        let pattern = Array(format.dateFormat ?? "y-MM-dd")
        var i = 0
        while i < pattern.count {
            let ch = pattern[i]; i += 1
            if ch == "'" {
                if !field.isEmpty { flushField(); marked += "\u{e000}" }
                if i < pattern.count && pattern[i] == "'" { literal.append(ch); i += 1 } else { quoted.toggle() }
            } else if !quoted && ch.isASCII && ch.isLetter {
                if !literal.isEmpty { flushLiteral(); marked += "\u{e000}" }
                if let previous = field.first, previous != ch { flushField(); marked += "\u{e000}" }
                field.append(ch)
            } else {
                if !field.isEmpty { flushField(); marked += "\u{e000}" }
                literal.append(ch)
            }
        }
        flushField(); flushLiteral()
        intervalFormat.dateTemplate = resolvedFields
        format.dateFormat = marked
    }

    private func date(at milliseconds: Double, includingFraction: Bool = true) -> Date {
        let seconds = milliseconds / 1000
        if includingFraction && seconds.ulp < 0.0005 { return Date(timeIntervalSince1970:seconds + shift) }
        // Far from the epoch, Double seconds can round the last millisecond
        // of a day into the next day. Keep the whole second exact for ICU.
        let fraction = (milliseconds.truncatingRemainder(dividingBy:1000) + 1000).truncatingRemainder(dividingBy:1000)
        return Date(timeIntervalSince1970:(milliseconds-fraction)/1000 + shift)
    }

    func parts(at milliseconds: Double) -> [IntlPart] { parts(at:milliseconds,using:format) }

    private func parts(at milliseconds: Double, using formatter: DateFormatter) -> [IntlPart] {
        let text = formatter.string(from:date(at:milliseconds,includingFraction:false))
        let pieces = text.components(separatedBy:"\u{e000}")
        return zip(partTypes, pieces).map { type, value in
            if type == "fractionalSecond", let width = fieldWidths[type].flatMap(Int.init), digits.count == 10 {
                let ms = (Int(milliseconds.truncatingRemainder(dividingBy:1000)) + 1000) % 1000
                let numbers = [ms/100,ms/10%10,ms%10].prefix(width)
                return (type,Units(numbers.flatMap { String(digits[$0]).utf16 }))
            }
            return (type,Units(Self.dateSpaces(value).utf16))
        }
    }

    private static func dateSpaces(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202f}", with: " ").replacingOccurrences(of: "\u{2009}", with: " ")
    }

    func interval(from a: Double, to b: Double, left: [IntlPart], right: [IntlPart]) -> [(IntlPart,String)] {
        if left.flatMap(\.value) == right.flatMap(\.value) { return left.map { ($0,"shared") } }
        // DateIntervalFormatter collapses shared fields according to the locale's interval pattern.
        let text = intervalFormat.string(from:date(at:a),to:date(at:b))
        let rendered = Units(Self.dateSpaces(text).utf16)
        // Foundation's interval formatter uses a Julian cutover. Identify
        // complete endpoints in the actual locale pattern before replacing
        // them with the proleptic fields supplied by DateFormatter.
        let ce = -62_135_596_800_000.0
        if min(a,b) < -12_219_292_800_000 + JSCalendar.day, let makeEraFormat, let hybrid = hybridFormat {
            let oldLeft = parts(at:a,using:hybrid), oldRight = parts(at:b,using:hybrid)
            func complete(_ first: [IntlPart], _ last: [IntlPart], _ start: [IntlPart], _ end: [IntlPart]) -> [(IntlPart,String)]? {
                let prefix = first.flatMap(\.value), suffix = last.flatMap(\.value)
                guard !prefix.isEmpty, !suffix.isEmpty, prefix.count + suffix.count < rendered.count,
                      rendered.starts(with:prefix), rendered.suffix(suffix.count).elementsEqual(suffix) else { return nil }
                let separator = Units(rendered[prefix.count..<(rendered.count - suffix.count)])
                return start.map { ($0,"startRange") } + [(("literal",separator),"shared")] + end.map { ($0,"endRange") }
            }
            if let result = complete(oldLeft,oldRight,left,right) { return result }
            if min(a,b) < ce + JSCalendar.day, max(a,b) >= ce - JSCalendar.day {
                for width in ["short","narrow","long"] {
                    let endpoint = eraFormats[width] ?? makeEraFormat(width)
                    eraFormats[width] = endpoint
                    guard let hybrid = endpoint.hybridFormat else { continue }
                    let first = endpoint.parts(at:a,using:hybrid), last = endpoint.parts(at:b,using:hybrid)
                    let start = endpoint.parts(at:a), end = endpoint.parts(at:b)
                    if let result = complete(first,last,start,end) { return result }
                    // Some interval patterns retain the original month form
                    // while the standalone era skeleton uses a month name.
                    func addingEra(_ parts: [IntlPart], from marked: [IntlPart]) -> [IntlPart] {
                        if marked.first?.type == "era" { return marked.prefix { $0.type == "era" || $0.type == "literal" } + parts }
                        if marked.last?.type == "era" { return parts + marked.reversed().prefix { $0.type == "era" || $0.type == "literal" }.reversed() }
                        return parts
                    }
                    if let match = complete(addingEra(oldLeft,from:first),addingEra(oldRight,from:last),
                                            addingEra(left,from:start),addingEra(right,from:end)) { return match }
                }
            }
        }
        // ICU may omit a common month, day period or year on one side. Match
        // whole date fields so repeated digits retain their position and type.
        func endpoint(_ fields: [IntlPart], prefix: Bool) -> (parts: [IntlPart], length: Int) {
            var best: ([IntlPart], Int) = ([], 0)
            for start in fields.indices {
                var units: Units = []
                for i in start..<fields.count {
                    units += fields[i].value
                    let matches = prefix ? rendered.starts(with:units) : rendered.suffix(units.count).elementsEqual(units)
                    // Omitted fields also omit their adjoining punctuation.
                    // A space at an abbreviated endpoint belongs to the separator.
                    let boundary = prefix ? (i == fields.count-1 || fields[i].type != "literal")
                                          : (start == 0 || fields[start].type != "literal")
                    if matches && boundary && units.count > best.1 { best = (Array(fields[start...i]), units.count) }
                }
            }
            return best
        }
        // Some interval patterns use different punctuation from the single
        // date pattern. Match each endpoint's fields in order and use the
        // repeated fields to identify the two spans, including their literals.
        if let separator = rendered.firstIndex(where:{ [0x2013,0x2014,0x301c,0xff5e,0x7e].contains($0) }) {
            func endpointParts(_ segment: Units, fields: [IntlPart]) -> [IntlPart]? {
                let fields = fields.filter { $0.type != "literal" && !$0.value.isEmpty }
                // The interval pattern can choose a different width or hour
                // cycle at midnight and noon. Preserve the glyphs it actually used.
                let figures = digits.map { Units(String($0).utf16) }
                func hourForms(_ value: Units) -> [Units] {
                    var remaining = value[...], number = 0
                    while !remaining.isEmpty {
                        guard let i = figures.firstIndex(where:{remaining.starts(with:$0)}) else { return [value] }
                        number = number * 10 + i; remaining = remaining.dropFirst(figures[i].count)
                        if number > 24 { return [value] }
                    }
                    var values = [number]
                    if number == 12 || number == 24 { values.append(0) }
                    if number == 0 { values += [12,24] }
                    return values.flatMap { n -> [Units] in
                        let ones = figures[n%10], two = figures[n/10] + ones
                        return n < 10 ? [ones,two] : [two]
                    }
                }
                let forms = fields.map { $0.type == "hour" ? hourForms($0.value) : [$0.value] }
                var parts: [IntlPart] = [], i = 0, next = 0
                while i < segment.count {
                    var match: (index:Int,value:Units)?
                    for j in next..<fields.count {
                        for value in forms[j] where segment[i...].starts(with:value) {
                            if match.map({$0.value.count < value.count}) ?? true { match = (j,value) }
                        }
                    }
                    if let match {
                        parts.append((fields[match.index].type,match.value))
                        i += match.value.count; next = match.index+1
                    } else {
                        if figures.contains(where:{segment[i...].starts(with:$0)}) { return nil }
                        if parts.last?.type == "literal" { parts[parts.count-1].value.append(segment[i]) }
                        else { parts.append(("literal",[segment[i]])) }
                        i += 1
                    }
                }
                return parts
            }
            if let start = endpointParts(Units(rendered[..<separator]),fields:left),
               let end = endpointParts(Units(rendered[(separator+1)...]),fields:right) {
                let types = Set(start.map(\.type)).intersection(end.map(\.type)).subtracting(["literal"])
                func span(_ fields: [IntlPart], source: String) -> [(IntlPart,String)]? {
                    guard let first = fields.firstIndex(where:{types.contains($0.type)}),
                          let last = fields.lastIndex(where:{types.contains($0.type)}) else { return nil }
                    return fields.enumerated().map { i,part in (part,(first...last).contains(i) ? source : "shared") }
                }
                if let first = span(start,source:"startRange"), let last = span(end,source:"endRange") {
                    var result: [(IntlPart,String)] = []
                    let middle: (IntlPart,String) = (("literal",[rendered[separator]]),"shared")
                    for (part,source) in first + [middle] + last {
                        if part.type == "literal", result.last?.0.type == "literal", result.last?.1 == source {
                            result[result.count-1].0.value += part.value
                        } else { result.append((part,source)) }
                    }
                    return result
                }
            }
        }
        let first = endpoint(left,prefix:true), last = endpoint(right,prefix:false)
        if first.length > 0 && last.length > 0 && first.length + last.length < rendered.count {
            let separator = Units(rendered[first.length..<(rendered.count-last.length)])
            if !separator.contains(where:{ (48...57).contains($0) }) {
                func labeled(_ parts: [IntlPart], other: [IntlPart], source: String) -> [(IntlPart,String)] {
                    let types = Set(other.map(\.type))
                    var labels = parts.map { p in p.type == "literal" || types.contains(p.type) ? source : "shared" }
                    for i in parts.indices where parts[i].type == "literal" {
                        if i > 0 && labels[i-1] == "shared" || i+1 < parts.count && labels[i+1] == "shared" { labels[i] = "shared" }
                    }
                    return Array(zip(parts,labels))
                }
                return labeled(first.parts,other:last.parts,source:"startRange")
                    + [(("literal",separator),"shared")]
                    + labeled(last.parts,other:first.parts,source:"endRange")
            }
        }
        let fields = left + right
        var rest = Self.dateSpaces(text)[...], out: [(IntlPart,String)] = []
        while !rest.isEmpty {
            if let f = fields.filter({ $0.type != "literal" && !$0.value.isEmpty && rest.hasPrefix(String(decoding:$0.value,as:UTF16.self)) }).max(by: { $0.value.count < $1.value.count }) {
                let l = left.contains { $0.type == f.type && $0.value == f.value }, r = right.contains { $0.type == f.type && $0.value == f.value }
                out.append((f,l && r ? "shared" : l ? "startRange" : "endRange"))
                rest = rest.dropFirst(String(decoding:f.value,as:UTF16.self).count)
            } else {
                let piece = Units(String(rest.removeFirst()).utf16)
                if out.last?.0.type == "literal" { out[out.count-1].0.value += piece }
                else { out.append((("literal",piece),"shared")) }
            }
        }
        return out
    }
}

// Foundation supplies the same platform calendar data used by the system JSC.
// Convert to epoch days at UTC midnight so machine time-zone settings cannot
// change the calendar fields of a Temporal plain date.
struct RegionalCalendar {
    let name: String
    let calendar: Calendar
    static func usesLunisolarArithmetic(_ name: String) -> Bool {
        name == "hebrew" || name == "chinese" || name == "dangi"
    }
    var lunisolar: Bool { Self.usesLunisolarArithmetic(name) }
    static func gregorianMonths(_ name: String) -> Bool {
        ["iso8601","gregory","japanese","buddhist","roc"].contains(name)
    }

    init?(_ name: String) {
        let id: Calendar.Identifier
        switch name {
        case "japanese": id = .japanese
        case "buddhist": id = .buddhist
        case "roc": id = .republicOfChina
        case "chinese": id = .chinese
        case "dangi":
            if #available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *) { id = .dangi }
            else { return nil }
        case "hebrew": id = .hebrew
        case "coptic": id = .coptic
        case "ethiopic": id = .ethiopicAmeteMihret
        case "ethioaa": id = .ethiopicAmeteAlem
        case "indian": id = .indian
        case "persian": id = .persian
        case "islamic", "islamic-rgsa": id = .islamic
        case "islamic-civil": id = .islamicCivil
        case "islamic-tbla": id = .islamicTabular
        case "islamic-umalqura": id = .islamicUmmAlQura
        default: return nil
        }
        self.name = name
        var cal = Calendar(identifier:id)
        guard let utc = TimeZone(secondsFromGMT:0) else { return nil }
        cal.timeZone = utc
        self.calendar = cal
    }

    static let japaneseEras: [(name: String, year: Int, month: Int, day: Int)] = [
        ("reiwa",2019,5,1), ("heisei",1989,1,8), ("showa",1926,12,25),
        ("taisho",1912,7,30), ("meiji",1868,1,1)
    ]

    struct Fields {
        let year: Int, month: Int, code: Int, day: Int
        let era: String?, eraYear: Int?
        let daysInYear: Int, daysInMonth: Int, monthsInYear: Int
        let leap: Bool
    }

    private func epochDay(_ date: Date) -> Int? {
        Int(exactly:(date.timeIntervalSince1970 / 86_400).rounded(.down))
    }

    // DateInterval.contains includes its end. Calendar years are half-open.
    private func requiresWideLunarCalendar(_ day: Int) -> Bool {
        guard name == "chinese" || name == "dangi" else { return false }
        let date = Date(timeIntervalSince1970:Double(day)*86_400)
        guard let year = calendar.dateInterval(of:.year,for:date) else { return true }
        return date < year.start || date >= year.end
    }

    func fields(on day: Int) -> Fields? {
        if requiresWideLunarCalendar(day) { return LunarCalendar(name).fields(on:day) }
        let date = Date(timeIntervalSince1970: Double(day) * 86_400)
        var keys: Set<Calendar.Component> = [.era,.year,.month,.day]
        if #available(macOS 14, iOS 17, tvOS 17, watchOS 10, *) { keys.insert(.isLeapMonth) }
        let c = calendar.dateComponents(keys, from:date)
        guard let rawYear = c.year, var number = c.month, var d = c.day,
              let yr = calendar.dateInterval(of:.year, for:date),
              let month = calendar.dateInterval(of:.month, for:date),
              let daysInMonth = calendar.range(of:.day, in:.month, for:date)?.count,
              let daysInYear = calendar.range(of:.day, in:.year, for:date)?.count else { return nil }
        let monthsInYear: Int, ordinal: Int
        if lunisolar {
            guard let count = calendar.dateComponents([.month], from:yr.start, to:yr.end).month,
                  let prior = calendar.dateComponents([.month], from:yr.start, to:month.start).month,
                  (12...13).contains(count), (0..<count).contains(prior) else { return nil }
            monthsInYear = count; ordinal = prior + 1
        } else {
            monthsInYear = ["coptic","ethiopic","ethioaa"].contains(name) ? 13 : 12
            ordinal = number
        }
        let iso = JSCalendar.parts(Double(day) * JSCalendar.day).fields
        var year = rawYear, eraYear: Int? = rawYear, era: String?
        switch name {
        case "chinese","dangi":
            guard let start = epochDay(yr.start), abs(Double(start)) < 101_000_000 else { return nil }
            year = Int(JSCalendar.parts(Double(start)*JSCalendar.day).fields[0]); eraYear = nil
        case "japanese":
            year = Int(iso[0])
            if year < 1873 {
                number = Int(iso[1])+1; d = Int(iso[2])
                era = year > 0 ? "ce" : "bce"; eraYear = year > 0 ? year : 1-year
            } else if let e = Self.japaneseEras.first(where: {
                (year,number,d) >= ($0.year,$0.month,$0.day)
            }) { era = e.name; eraYear = year-e.year+1 }
        case "buddhist": year -= 543; era = "be"
        case "roc": year = c.era == 0 ? 1-rawYear : rawYear; era = c.era == 0 ? "broc" : "roc"
        case "coptic": year = c.era == 0 ? 1-rawYear : rawYear; era = "am"
        case "ethiopic": year = c.era == 0 ? rawYear-5500 : rawYear; era = "am"
        case "ethioaa": era = "aa"
        case "hebrew": era = "am"
        case "indian": era = "shaka"
        case "persian": era = "ap"
        default: era = "ah"
        }
        let code = name == "hebrew" ? (number == 6 ? -5 : number > 6 ? number-1 : number) : c.isLeapMonth == true ? -number : number
        let leap = lunisolar ? monthsInYear > 12 : daysInYear > (name.hasPrefix("islamic") ? 354 : 365)
        return Fields(year:year, month:name == "japanese" ? number : ordinal, code:code, day:d,
                      era:era, eraYear:eraYear, daysInYear:daysInYear, daysInMonth:daysInMonth,
                      monthsInYear:monthsInYear, leap:leap)
    }
}

extension RegionalCalendar {
    // The first month of each calendar year is a stable anchor, including
    // years with an inserted month. Work in UTC for all calendar operations.
    private func firstMonth(of year: Int) -> Date? {
        guard (-300_000...300_000).contains(year) else { return nil }
        if name == "chinese" || name == "dangi" {
            let midpoint = Date(timeIntervalSince1970:TemporalCivil.days(Double(year),7,1)*86_400)
            return calendar.dateInterval(of:.year, for:midpoint)?.start
        }
        var parts = DateComponents()
        parts.month = 1; parts.day = 1; parts.year = year
        var cal = calendar
        switch name {
        case "japanese","buddhist":
            cal = Calendar(identifier:.buddhist)
            cal.timeZone = calendar.timeZone
            parts.year = year + 543
        case "roc","coptic":
            parts.era = year > 0 ? 1 : 0
            parts.year = year > 0 ? year : 1-year
        case "ethiopic":
            parts.era = year > 0 ? 1 : 0
            parts.year = year > 0 ? year : year + 5500
        default: break
        }
        return cal.date(from:parts)
    }

    struct Month {
        let start: Int, code: Int, length: Int
    }

    func months(in year: Int) -> [Month]? {
        guard (-300_000...300_000).contains(year) else { return nil }
        if requiresWideLunarCalendar(Int(TemporalCivil.days(Double(year),7,1))) { return LunarCalendar(name).months(in:year) }
        guard let first = firstMonth(of:year), let firstDay = epochDay(first),
              abs(Double(firstDay)) <= 100_001_000,
              let firstFields = fields(on:firstDay), firstFields.year == year else { return nil }
        var result: [Month] = []
        for i in 0..<firstFields.monthsInYear {
            guard let date = calendar.date(byAdding:.month, value:i, to:first),
                  let start = epochDay(date), let f = fields(on:start), f.year == year else { return nil }
            result.append(Month(start:start,code:f.code,length:f.daysInMonth))
        }
        return result
    }
}

extension RegionalCalendar {
    func moveMonths(_ n: Int, from day: Int, poll: () throws -> Void) rethrows -> Int? {
        guard abs(Double(n)) <= 7_500_000 else { return nil }
        if n == 0 { return day }
        let date = Date(timeIntervalSince1970:Double(day)*86_400)
        // Use Calendar's constant-time path whenever both endpoints are in its domain.
        let estimate = Int(Double(day) + Double(n)*29.53059)
        if !requiresWideLunarCalendar(day) && !requiresWideLunarCalendar(estimate),
           let moved = calendar.date(byAdding:.month,value:n,to:date).flatMap(epochDay),
           !requiresWideLunarCalendar(moved) { return moved }
        guard name == "chinese" || name == "dangi" else { return nil }
        let cal = LunarCalendar(name)
        var current = day
        for _ in 0..<abs(n) {
            try poll()
            guard let next = cal.adjacentMonth(from:current,direction:n.signum()) else { return nil }
            current = next
        }
        return current
    }

    func monthsBetween(_ startDay: Int, _ endDay: Int, poll: () throws -> Void) rethrows -> Int? {
        if requiresWideLunarCalendar(startDay) || requiresWideLunarCalendar(endDay) {
            let direction = startDay < endDay ? 1 : -1, cal = LunarCalendar(name)
            var day = startDay, count = 0
            while direction > 0 ? day < endDay : day > endDay {
                try poll()
                guard let next = cal.adjacentMonth(from:day,direction:direction) else { return nil }
                day = next
                count += direction
            }
            return day == endDay ? count : nil
        }
        let start = Date(timeIntervalSince1970:Double(startDay)*86_400)
        let end = Date(timeIntervalSince1970:Double(endDay)*86_400)
        return calendar.dateComponents([.month],from:start,to:end).month
    }
}

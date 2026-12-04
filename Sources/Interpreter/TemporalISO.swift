// Temporal uses an explicit UTC offset and a nanosecond fraction. Date.parse
// also accepts legacy and local dates and cannot represent that fraction.
struct InstantStringParser {
    let text: Units
    private var i = 0
    private(set) var hasDateTimeSeparator = false
    private(set) var zoneAnnotation: String?
    private(set) var calendarAnnotation: String?

    init(_ text: Units) { self.text = text }

    private var next: UInt16? { i < text.count ? text[i] : nil }
    private mutating func eat(_ c: UInt16) -> Bool {
        guard next == c else { return false }
        i += 1
        return true
    }

    private mutating func digits(_ count: Int) -> Int? {
        let start = i
        var value = 0
        for _ in 0..<count {
            guard let c = next, (48...57).contains(c) else { i = start; return nil }
            value = value * 10 + Int(c - 48)
            i += 1
        }
        return value
    }

    private mutating func clock() -> (seconds: Int, nanos: Int)? {
        guard let h = digits(2), h < 24 else { return nil }
        let colon = eat(58)
        guard let m = digits(2) else { return colon ? nil : (h * 3600,0) }
        guard m < 60 else { return nil }
        let secondsColon = colon && eat(58)
        let minutes = (h * 60 + m) * 60
        if colon && !secondsColon { return (minutes,0) }
        guard let s = digits(2) else { return secondsColon ? nil : (minutes,0) }
        guard s <= 60 else { return nil }
        var nanos = 0
        if eat(46) || eat(44) {
            let start = i
            for _ in 0..<9 { nanos = nanos * 10 + (digits(1) ?? 0) }
            if i == start { return nil }
        }
        return (minutes + min(59,s),nanos)
    }

    private mutating func annotations() -> Bool {
        var calendar: Bool?, zone = false, keySeen = false
        while eat(91) {
            let critical = eat(33)
            let start = i
            while let c = next, c != 93 { i += 1 }
            let part = text[start..<i]
            guard !part.isEmpty, eat(93) else { return false }
            func lower(_ c: UInt16) -> Bool { (97...122).contains(c) }
            func alnum(_ c: UInt16) -> Bool { lower(c) || (65...90).contains(c) || (48...57).contains(c) }
            if let eq = part.firstIndex(of:61) {
                keySeen = true
                let key = part[..<eq], value = part[(eq + 1)...]
                guard let first = key.first, lower(first) || first == 95,
                      key.allSatisfy({ lower($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }),
                      !value.isEmpty, value.split(separator:45,omittingEmptySubsequences:false).allSatisfy({ !$0.isEmpty && $0.allSatisfy(alnum) }) else { return false }
                if key.elementsEqual("u-ca".utf16) {
                    if let previous = calendar, previous || critical { return false }
                    if calendar == nil { calendarAnnotation = String(decoding:value,as:UTF16.self) }
                    calendar = critical
                } else if critical { return false }
            } else {
                guard !zone, !keySeen else { return false }
                zone = true
                zoneAnnotation = String(decoding:part,as:UTF16.self)
                if part.first == 43 || part.first == 45 {
                    guard (try? HostDateFormat.zone(String(decoding:part,as:UTF16.self))) != nil else { return false }
                } else {
                    guard part.split(separator:47, omittingEmptySubsequences:false).allSatisfy({ component in
                        guard component.count <= 14, let c = component.first, (65...90).contains(c) || lower(c) || c == 95 || c == 46,
                              !component.elementsEqual([46]), !component.elementsEqual([46,46]) else { return false }
                        return component.allSatisfy { alnum($0) || [95,45,43,46].contains($0) }
                    }) else { return false }
                }
            }
        }
        return i == text.count
    }

    private mutating func dateAndTime(requireTime: Bool = true) -> (year:Int, month:Int, day:Int, time:(seconds:Int,nanos:Int))? {
        let negative = eat(45), expanded = negative || eat(43)
        guard let y = digits(expanded ? 6 : 4), !(negative && y == 0) else { return nil }
        let year = negative ? -y : y, extended = eat(45)
        guard let m = digits(2), (1...12).contains(m), !extended || eat(45), let d = digits(2) else { return nil }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let days = [31,leap ? 29 : 28,31,30,31,30,31,31,30,31,30,31]
        guard (1...days[m-1]).contains(d) else { return nil }
        guard eat(84) || eat(116) || eat(32) else {
            guard !requireTime, next == nil || next == 91 else { return nil }
            return (year, m, d, (seconds: 0, nanos: 0))
        }
        hasDateTimeSeparator = true
        guard let time = clock() else { return nil }
        return (year,m,d,time)
    }

    // A compact time can also be an ISO month-day or year-month. The leading
    // T explicitly selects the time grammar in that case.
    private static func ambiguousTime(_ raw: Units.SubSequence) -> Bool {
        guard raw.count >= 4 && raw.count <= 7 else { return false }
        let text = Array(raw)
        let dash = text.firstIndex(of:45)
        if let dash, (dash != 2 && dash != 4 || dash + 3 != text.count) { return false }
        let digits = text.filter { $0 != 45 }
        guard digits.allSatisfy({ (48...57).contains($0) }) else { return false }
        func pair(_ at: Int) -> Int { 10 * Int(digits[at] - 48) + Int(digits[at+1] - 48) }
        if digits.count == 4 {
            let month = pair(0), day = pair(2), lengths = [31,29,31,30,31,30,31,31,30,31,30,31]
            return (1...12).contains(month) && (1...lengths[month-1]).contains(day)
        }
        return digits.count == 6 && (1...12).contains(pair(4))
    }

    mutating func plainTime() -> Int? {
        let start = i
        var time: (seconds:Int,nanos:Int)?
        if let date = dateAndTime() { time = date.time }
        else {
            i = start
            let prefix = eat(84) || eat(116)
            let from = i
            time = clock()
            if !prefix {
                let token = text[from...].prefix { $0 != 91 }
                if Self.ambiguousTime(token) { return nil }
            }
        }
        guard let time else { return nil }
        if (next == 43 || next == 45) && utcOffset() == nil { return nil }
        guard annotations() else { return nil }
        return time.seconds * 1_000_000_000 + time.nanos
    }

    mutating func civilDateTime() -> (fields:[Double], time:Int, calendar:String)? {
        guard let date = dateAndTime(requireTime:false) else { return nil }
        if next == 43 || next == 45 {
            guard utcOffset() != nil else { return nil }
        }
        guard annotations() else { return nil }
        return ([Double(date.year),Double(date.month),Double(date.day)],date.time.seconds*1_000_000_000 + date.time.nanos,calendarAnnotation ?? "iso8601")
    }

    // Parse the abbreviated ISO productions with an explicit reference date.
    func partialDate(monthDay: Bool) -> (fields:[Double], time:Int, calendar:String)? {
        let end = text.firstIndex(of:91) ?? text.endIndex
        var core = Units(text[..<end])
        if monthDay {
            if core.starts(with:[45,45]) { core.removeFirst(2) }
            guard core.count == 4 || core.count == 5 && core[2] == 45 else { return nil }
            if core.count == 4 { core.insert(45,at:2) }
            core = Units("1972-".utf16) + core
        } else {
            let width = core.first == 45 || core.first == 43 ? 7 : 4
            guard core.count == width+2 || core.count == width+3 && core[width] == 45 else { return nil }
            if core.count == width+2 { core.insert(45,at:width) }
            core += Units("-01".utf16)
        }
        var parser = InstantStringParser(core + Units(text[end...]))
        return parser.civilDateTime()
    }

    mutating func zonedDateTime() -> (fields:[Double],time:Int,zone:String,calendar:String,offset:Int?,utc:Bool,offsetInMinutes:Bool)? {
        guard let date = dateAndTime(requireTime:false) else { return nil }
        let utc = eat(90) || eat(122)
        var offset: Int?
        var offsetInMinutes = false
        if utc { offset = 0 }
        else if next == 43 || next == 45 {
            let start = i
            guard let span = utcOffset() else { return nil }
            offsetInMinutes = i-start <= 6
            offset = span.seconds * 1_000_000_000 + span.nanos
        }
        guard annotations(), let zone = zoneAnnotation else { return nil }
        return ([Double(date.year),Double(date.month),Double(date.day)],date.time.seconds*1_000_000_000 + date.time.nanos,zone,calendarAnnotation ?? "iso8601",offset,utc,offsetInMinutes)
    }

    // A time-zone annotation takes precedence over a numeric offset. Without
    // an annotation a sub-minute offset is not a valid zone identifier.
    mutating func timeZoneIdentifier() -> String? {
        guard dateAndTime(requireTime:false) != nil else { return nil }
        var offset: String?
        if eat(90) || eat(122) { offset = "UTC" }
        else if next == 43 || next == 45 {
            let start = i
            guard utcOffset() != nil else { return nil }
            let raw = text[start..<i]
            if raw.count <= 6 { offset = String(decoding:raw,as:UTF16.self) }
        }
        guard annotations() else { return nil }
        return zoneAnnotation ?? offset
    }

    mutating func offsetNanoseconds() -> Int? {
        guard let offset = utcOffset(), i == text.count else { return nil }
        return offset.seconds*1_000_000_000 + offset.nanos
    }

    private mutating func utcOffset() -> (seconds:Int,nanos:Int)? {
        let minus = eat(45)
        guard minus || eat(43) else { return nil }
        let start = i
        guard let span = clock() else { return nil }
        let digits = text[start..<i].prefix { $0 != 46 && $0 != 44 }.filter { $0 != 58 }
        guard digits.count < 6 || !digits.suffix(2).elementsEqual([54,48]) else { return nil }
        return minus ? (-span.seconds,-span.nanos) : span
    }

    mutating func parse() throws -> BigInteger? {
        guard let (year,m,d,time) = dateAndTime() else { return nil }
        var offset = (seconds:0,nanos:0)
        if !eat(90) && !eat(122) {
            guard let span = utcOffset() else { return nil }
            offset = span
        }
        guard annotations() else { return nil }
        let day = JSCalendar.make([Double(year),Double(m-1),Double(d),0,0,0,0]) / 1000
        let seconds = day + Double(time.seconds-offset.seconds)
        return try BigInteger.from(seconds).times(TemporalScale.second).adding(BigInteger.from(Double(time.nanos-offset.nanos)))
    }
}

enum TemporalScale {
    static let second = BigInteger([1_000_000_000])
    static let millisecond = BigInteger([1_000_000])
    static let fields = ["years","months","weeks","days","hours","minutes","seconds","milliseconds","microseconds","nanoseconds"]
    static let factors: [Double] = [0,0,0,86_400_000_000_000,3_600_000_000_000,60_000_000_000,1_000_000_000,1_000_000,1_000,1]
    static let limit = BigInteger([0x6f000000,0x60162f51,0x1d4])

    // Only used after splitting a bounded epoch value into seconds and a fraction.
    static func number(_ v: BigInteger) -> Double {
        let n = v.words.reversed().reduce(0.0) { $0 * 4_294_967_296 + Double($1) }
        return v.negative ? -n : n
    }

    // Round the exact quotient once, including ties, before scaling it by a
    // power of two. All Temporal counts are within the normal binary64 range.
    static func ratio(_ numerator: BigInteger, _ denominator: BigInteger) throws -> Double {
        if numerator.isZero { return 0 }
        let n = numerator.magnitude
        var exponent = n.bitCount - denominator.bitCount
        if exponent >= 0 {
            if try n < denominator.shifted(exponent) { exponent -= 1 }
        } else if try n.shifted(-exponent) < denominator { exponent -= 1 }
        let shift = 52 - exponent
        let divisor = try shift >= 0 ? denominator : denominator.shifted(-shift)
        let scaled = try shift >= 0 ? n.shifted(shift) : n
        let (q,r) = try scaled.divided(divisor)
        let twice = try r.adding(r)
        let up = twice > divisor || twice == divisor && (q.words.first ?? 0) & 1 != 0
        let significand = number(q) + (up ? 1 : 0)
        return Double(sign:numerator.negative ? .minus : .plus,exponent:exponent-52,significand:significand)
    }

    static func split(_ ns: BigInteger, by unit: BigInteger) throws -> (BigInteger,BigInteger) {
        let (q,r) = try ns.divided(unit)
        if r.negative { return try (q.adding(BigInteger.one.negated),r.adding(unit)) }
        return (q,r)
    }
}

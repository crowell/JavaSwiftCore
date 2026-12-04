struct DifferenceOptions {
    let largest: Int
    let smallest: Int
    let step: Double
    let mode: String
}

extension JavaScriptRealm {
    func temporalOptions(_ value: Value) throws -> Value {
        if value.same(.undefined) || objectID(value) != nil { return value }
        throw typeError("Options must be an object")
    }

    func temporalOption(_ object: Value, _ key: String) throws -> Value {
        try object.same(.undefined) ? .undefined : property(object,Units(key.utf16))
    }

    func unit(_ object: Value, _ key: String, default fallback: Int?, minimum: Int) throws -> Int? {
        let value = try temporalOption(object,key)
        return try unitValue(value,key,default:fallback,minimum:minimum)
    }

    private func unitValue(_ value: Value, _ key: String, default fallback: Int?, minimum: Int) throws -> Int? {
        if value.same(.undefined) { return fallback }
        let name = try String(decoding:textValue(value),as:UTF16.self)
        if name == "auto" {
            if key == "largestUnit" { return fallback }
            throw rangeError(key + " cannot be \"auto\"")
        }
        guard let i = TemporalScale.fields.firstIndex(where:{ $0 == name || $0.dropLast() == name }) else {
            throw rangeError("invalid Temporal unit")
        }
        guard i >= minimum else {
            throw rangeError(key + " is a disallowed unit")
        }
        return i
    }

    func increment(_ options: Value) throws -> Double {
        let value = try temporalOption(options,"roundingIncrement")
        if value.same(.undefined) { return 1 }
        let n = try numberValue(value).rounded(.towardZero)
        guard (1...1_000_000_000).contains(n) else { throw rangeError("roundingIncrement is out of range") }
        return n
    }

    func roundingMode(_ options: Value, default fallback: String) throws -> String {
        let value = try temporalOption(options,"roundingMode")
        if value.same(.undefined) { return fallback }
        let name = try String(decoding:textValue(value),as:UTF16.self)
        guard ["floor","trunc","ceil","expand","halfFloor","halfTrunc","halfCeil","halfExpand","halfEven"].contains(name) else {
            throw rangeError("Invalid roundingMode")
        }
        return name
    }

    // Instant rounding chooses a position within a civil day, also before 1970.
    // Duration rounding instead applies directional modes to a signed difference.
    func roundNanoseconds(_ n: BigInteger, quantum: Double, mode: String, signed: Bool) throws -> BigInteger {
        try roundNanoseconds(n,by:BigInteger.from(quantum),mode:mode,signed:signed)
    }

    func roundNanoseconds(_ n: BigInteger, by factor: BigInteger, mode: String, signed: Bool) throws -> BigInteger {
        let (q,r) = try TemporalScale.split(n,by:factor)
        if r.isZero { return n }
        let negative = signed && n.negative
        let up: Bool
        switch mode {
        case "floor": up = false
        case "trunc": up = negative
        case "ceil": up = true
        case "expand": up = !negative
        default:
            let twice = try r.adding(r)
            if twice == factor {
                switch mode {
                case "halfCeil": up = true
                case "halfTrunc": up = negative
                case "halfExpand": up = !negative
                case "halfEven": up = (q.words.first ?? 0) & 1 != 0
                default: up = false
                }
            } else { up = twice > factor }
        }
        return try (up ? q.adding(.one) : q).times(factor)
    }

    func timeRounding(_ options: Value, plainTime: Bool, allowDay: Bool) throws -> (unit:Int,quantum:Double,mode:String) {
        let step: Double, mode: String, i: Int
        if case .string(let s) = options {
            let text = String(decoding:s,as:UTF16.self)
            guard let index = TemporalScale.fields.firstIndex(where:{ $0 == text || $0.dropLast() == text }) else {
                throw rangeError("smallestUnit is an invalid Temporal unit")
            }
            guard index >= (allowDay ? 3 : 4) else { throw rangeError("smallestUnit is a disallowed unit") }
            step = 1; mode = "halfExpand"; i = index
        } else {
            let obj = try temporalOptions(options)
            step = try increment(obj)
            mode = try roundingMode(obj,default:"halfExpand")
            guard let index = try unit(obj,"smallestUnit",default:nil,minimum:allowDay ? 3 : 4) else { throw rangeError("smallestUnit is required") }
            i = index
        }
        let quantum = step * TemporalScale.factors[i]
        let maximum = i == 3 ? 1 : plainTime ? Double([24,60,60,1000,1000,1000][i-4]) : TemporalScale.factors[3] / TemporalScale.factors[i]
        guard (!plainTime || i == 3 || step < maximum), maximum.truncatingRemainder(dividingBy:step) == 0 else { throw rangeError("Invalid roundingIncrement") }
        return (i,quantum,mode)
    }

    func roundedWallTime(_ time: Int, unit: Int, quantum: Double, mode: String) throws -> Int {
        // Round the selected field and its fraction. At a tie the parity of a
        // preceding field must not influence the half-even choice.
        let period = unit <= 4 ? PlainClock.day : PlainClock.factors[unit - 5]
        let fraction = time % period
        let rounded = try roundNanoseconds(BigInteger.from(Double(fraction)),quantum:quantum,mode:mode,signed:false)
        return time - fraction + Int(TemporalScale.number(rounded))
    }

    func roundedInstant(_ n: BigInteger, options: Value, plainTime: Bool = false, allowDay: Bool = false) throws -> BigInteger {
        guard !options.same(.undefined) else { throw typeError("rounding options are required") }
        let rounding = try timeRounding(options,plainTime:plainTime,allowDay:allowDay)
        return try roundNanoseconds(n,quantum:rounding.quantum,mode:rounding.mode,signed:false)
    }

    func differenceOptions(_ value: Value, defaultLargest: Int, minimum: Int, dateOnly: Bool) throws -> DifferenceOptions {
        let obj = try temporalOptions(value)
        let largest = try unit(obj,"largestUnit",default:nil,minimum:0)
        let step = try increment(obj)
        let mode = try roundingMode(obj,default:"trunc")
        let defaultSmallest = dateOnly ? 3 : 9
        let smallest = try unit(obj,"smallestUnit",default:defaultSmallest,minimum:0) ?? defaultSmallest
        let first = largest ?? min(defaultLargest,smallest)
        if let largest, largest < minimum || (dateOnly && largest > 3) { throw rangeError("largestUnit is a disallowed unit") }
        if smallest < minimum || (dateOnly && smallest > 3) { throw rangeError("smallestUnit is a disallowed unit") }
        guard first <= smallest else { throw rangeError("smallestUnit must be smaller than largestUnit") }
        if smallest >= 4 {
            let radix = Double([24,60,60,1000,1000,1000][smallest-4])
            guard step < radix, radix.truncatingRemainder(dividingBy:step) == 0 else { throw rangeError("Invalid duration rounding options") }
        }
        return DifferenceOptions(largest:first,smallest:smallest,step:step,mode:mode)
    }

    func instantDifference(_ delta: BigInteger, options: Value, defaultLargest: Int = 6) throws -> Value {
        let opts = try differenceOptions(options,defaultLargest:defaultLargest,minimum:4,dateOnly:false)
        return try elapsedDuration(delta,options:opts)
    }

    func elapsedDuration(_ ns: BigInteger, options: DifferenceOptions) throws -> Value {
        let n = try roundNanoseconds(ns,quantum:options.step*TemporalScale.factors[options.smallest],mode:options.mode,signed:true)
        return try temporalObject(.duration(balanceDuration(n,from:options.largest)),prototype:prototypes["Temporal.Duration"])
    }

    func roundOrTotalDuration(_ fields: [Double], options argument: Value, total: Bool) throws -> Value {
        guard !argument.same(.undefined) else { throw typeError("Options are required") }
        let obj: Value
        if case .string = argument {
            var shorthand = HeapObject()
            shorthand.hidden(total ? "unit" : "smallestUnit",argument)
            obj = allocate(shorthand)
        } else { obj = try temporalOptions(argument) }
        let largestValue = total ? .undefined : try temporalOption(obj,"largestUnit")
        let largest = try unitValue(largestValue,"largestUnit",default:nil,minimum:0)
        let relative = try temporalOption(obj,"relativeTo")
        let anchor = try relativeAnchor(relative)
        if total {
            guard let i = try unit(obj,"unit",default:nil,minimum:0) else { throw rangeError("unit is required") }
            if let anchor { return try .number(relativeTotal(anchor,fields:fields,unit:i)) }
            guard i >= 3, fields.prefix(3).allSatisfy({ $0 == 0 }) else { throw rangeError("Calendar units require a relativeTo option") }
            let ns = try durationNanoseconds(fields)
            return try .number(TemporalScale.ratio(ns,BigInteger.from(TemporalScale.factors[i])))
        }
        let step = try increment(obj)
        let mode = try roundingMode(obj,default:"halfExpand")
        let smallest = try unit(obj,"smallestUnit",default:nil,minimum:0)
        guard smallest != nil || !largestValue.same(.undefined) else { throw rangeError("smallestUnit or largestUnit is required") }
        let to = smallest ?? 9, from = largest ?? min(to,fields.firstIndex { $0 != 0 } ?? 9)
        guard from <= to, to > 3 || from == to || step == 1 else { throw rangeError("Invalid duration rounding units") }
        if to > 3 {
            let radix = to == 4 ? 24.0 : to < 7 ? 60.0 : 1000.0
            guard step < radix, radix.truncatingRemainder(dividingBy:step) == 0 else { throw rangeError("Invalid roundingIncrement") }
        }
        if let anchor {
            let finish = try advanceRelative(anchor,fields:fields)
            if anchor.zone != nil, from <= 3, (to != 9 || step != 1), finish.epoch == anchor.epoch {
                var increment = [Double](repeating:0,count:10)
                increment[min(to,3)] = to <= 3 ? step : 1
                _ = try advanceRelative(anchor,fields:increment)
            }
            let opts = DifferenceOptions(largest:from,smallest:to,step:step,mode:mode)
            if from >= 4 {
                return try elapsedDuration(finish.epoch.adding(anchor.epoch.negated),options:opts)
            }
            return try calendarDifference(from:anchor.date,to:finish.date,start:anchor.epoch,finish:finish.epoch,zone:anchor.zone,since:false,options:opts)
        }
        guard from >= 3, fields.prefix(3).allSatisfy({ $0 == 0 }) else { throw rangeError("Calendar units require a relativeTo option") }
        let ns = try durationNanoseconds(fields)
        let factor = try BigInteger.from(TemporalScale.factors[to]).times(BigInteger.from(step))
        let rounded = try roundNanoseconds(ns,by:factor,mode:mode,signed:true)
        let record = try balanceDuration(rounded,from:from)
        try validateDuration(record)
        return temporalObject(.duration(record),prototype:prototypes["Temporal.Duration"])
    }

    func fractionalDigits(_ obj: Value) throws -> Int? {
        let fraction = try temporalOption(obj,"fractionalSecondDigits")
        var digits: Int?
        if case .number(let v) = fraction {
            guard v >= 0 && v < 10 else { throw rangeError("Invalid fractionalSecondDigits") }
            digits = Int(v)
        } else if !fraction.same(.undefined), try textValue(fraction) != Units("auto".utf16) { throw rangeError("Invalid fractionalSecondDigits") }
        return digits
    }

    func temporalPrecision(_ obj: Value, minimum: Int) throws -> (Int?,Int?,Double,String) {
        let digits = try fractionalDigits(obj)
        let mode = try roundingMode(obj,default:"trunc")
        let smallest = try unit(obj,"smallestUnit",default:nil,minimum:minimum)
        return try temporalPrecision(digits:digits,smallest:smallest,mode:mode,minimum:minimum)
    }

    func temporalPrecision(digits fraction: Int?, smallest: Int?, mode: String, minimum: Int) throws -> (Int?,Int?,Double,String) {
        if let smallest, smallest < minimum { throw rangeError("smallestUnit is a disallowed unit") }
        var digits = fraction
        let quantum: Double
        if let smallest { digits = max(0,(smallest - 6)*3); quantum = TemporalScale.factors[smallest] }
        else { quantum = (0..<(9 - (digits ?? 9))).reduce(1.0) { n,_ in n*10 } }
        return (digits,smallest,quantum,mode)
    }

    func formatInstant(_ n: BigInteger, options: Value) throws -> String {
        let obj = try temporalOptions(options)
        let requestedDigits = try fractionalDigits(obj)
        let mode = try roundingMode(obj,default:"trunc")
        let smallest = try unit(obj,"smallestUnit",default:nil,minimum:0)
        let tz = try temporalOption(obj,"timeZone")
        let zone = try tz.same(.undefined) ? nil : temporalZone(tz)
        let (digits,_,quantum,_) = try temporalPrecision(digits:requestedDigits,smallest:smallest,mode:mode,minimum:5)
        let rounded = try roundNanoseconds(n,quantum:quantum,mode:mode,signed:false)
        let (whole,rem) = try TemporalScale.split(rounded,by:TemporalScale.second)
        let seconds = TemporalScale.number(whole)
        let offset = try zone.map { try DateHost.zoneOffset($0, at:seconds) } ?? 0
        let iso = try JSCalendar.format((seconds + Double(offset))*1000,"toISOString")
        var result = String(iso.dropLast(smallest == 5 ? 8 : 5))
        var tail = String(Int(TemporalScale.number(rem)) + 1_000_000_000).dropFirst()
        if let digits { tail = tail.prefix(digits) }
        else { while tail.last == "0" { tail = tail.dropLast() } }
        if !tail.isEmpty { result += "." + tail }
        if zone == nil { return result + "Z" }
        let minutes = Int((Double(abs(offset))/60).rounded())
        let h = minutes/60, m = minutes%60
        return result + (offset < 0 ? "-" : "+") + (h < 10 ? "0" : "") + String(h) + ":" + (m < 10 ? "0" : "") + String(m)
    }
}

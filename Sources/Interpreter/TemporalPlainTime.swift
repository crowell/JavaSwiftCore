// An ISO wall-clock time fits exactly in a signed 64-bit integer. Durations
// can be much larger, so reduce their exact nanoseconds before converting.
enum PlainClock {
    static let names = ["hour", "minute", "second", "millisecond", "microsecond", "nanosecond"]
    static let limits = [24, 60, 60, 1000, 1000, 1000]
    static let factors = [3_600_000_000_000, 60_000_000_000, 1_000_000_000, 1_000_000, 1000, 1]
    static let day = 86_400_000_000_000

    static func field(_ time: Int, _ index: Int) -> Int { time / factors[index] % limits[index] }

    static func format(_ value: Int, digits: Int?, minutePrecision: Bool) -> String {
        func pair(_ index: Int) -> String { String(String(field(value,index) + 100).dropFirst()) }
        let clock = pair(0) + ":" + pair(1)
        if minutePrecision { return clock }
        var fraction = String(value % factors[2] + factors[2]).dropFirst()
        if let digits { fraction = fraction.prefix(digits) }
        else { while fraction.last == "0" { fraction = fraction.dropLast() } }
        return clock + ":" + pair(2) + (fraction.isEmpty ? "" : "." + fraction)
    }
}

extension JavaScriptRealm {
    func timeInteger(_ value: Value, property: Bool = false) throws -> Double {
        let number = try numberValue(value)
        if number.isNaN && !property { throw rangeError("Temporal.PlainTime argument must not be NaN") }
        guard number.isFinite else { throw rangeError(property ? "Temporal time properties must be finite" : "Temporal.PlainTime properties must be finite") }
        return number.rounded(.towardZero)
    }

    func timeFromFields(_ fields: [Double], constrain: Bool) throws -> Int {
        var time = 0
        for i in PlainClock.names.indices {
            let bounded = min(max(0,fields[i]),Double(PlainClock.limits[i] - 1))
            guard constrain || bounded == fields[i] else { throw rangeError(PlainClock.names[i] + " is out of range") }
            time += Int(bounded) * PlainClock.factors[i]
        }
        return time
    }

    func constrainTime(_ options: Value) throws -> Bool {
        let value = try temporalOption(temporalOptions(options),"overflow")
        if value.same(.undefined) { return true }
        switch try textValue(value) {
        case Units("constrain".utf16): return true
        case Units("reject".utf16): return false
        default: throw rangeError("overflow must be either \"constrain\" or \"reject\"")
        }
    }

    private func timeFields(_ object: Value, replacing time: Int, options: Value) throws -> Int {
        var any = false
        var fields = PlainClock.names.indices.map { Double(PlainClock.field(time,$0)) }
        // Reading these properties is observable. The order is alphabetical.
        for i in [0,4,3,1,5,2] {
            let v = try property(object,Units(PlainClock.names[i].utf16))
            if !v.same(.undefined) { any = true; fields[i] = try timeInteger(v,property:true) }
        }
        guard any else { throw typeError("Object must contain at least one Temporal time property") }
        return try timeFromFields(fields,constrain:constrainTime(options))
    }

    func toPlainTime(_ input: Value, options: Value = .undefined) throws -> Int {
        if let id = objectID(input) {
            let clock: Int?
            switch heap[id].temporal?.value {
            case .plainTime(let time): clock = time
            case .civil(let date,false): clock = date.time
            case .zoned(let epoch,let zone,let calendar): clock = try localCivil(epoch,zone:zone,calendar:calendar).time
            default: clock = nil
            }
            if let clock { _ = try constrainTime(options); return clock }
            return try timeFields(input,replacing:0,options:options)
        }
        guard case .string(let text) = input else { throw typeError("can only convert to PlainTime from object or string values") }
        var parser = InstantStringParser(text)
        guard let time = parser.plainTime() else { throw rangeError("invalid time string") }
        _ = try constrainTime(options)
        return time
    }

    func makePlainTime(_ time: Int) -> Value {
        temporalObject(.plainTime(time),prototype:prototypes["Temporal.PlainTime"])
    }

    func temporalZone(_ value: Value) throws -> String {
        if let id = objectID(value), case .zoned(_,let zone,_) = heap[id].temporal?.value { return zone }
        guard case .string(let text) = value else { throw typeError("time zone must be a string or ZonedDateTime") }
        let raw = String(decoding:text,as:UTF16.self)
        if let zone = try? HostDateFormat.zone(raw) { return zone }
        var parser = InstantStringParser(text)
        if let name = parser.timeZoneIdentifier(), let zone = try? HostDateFormat.zone(name) { return zone }
        throw rangeError("'" + raw + "' is not a valid time zone identifier")
    }

    func plainTimeMethod(_ name: String, _ receiver: Value, _ args: [Value]) throws -> Value {
        let a = args.first ?? .undefined, b = args.count > 1 ? args[1] : .undefined
        switch name {
        case "Temporal.PlainTime.from": return try makePlainTime(toPlainTime(a,options:b))
        case "Temporal.PlainTime.compare":
            let left = try toPlainTime(a), right = try toPlainTime(b)
            return .number(left == right ? 0 : left < right ? -1 : 1)
        default: break
        }
        let method = String(name.dropFirst("Temporal.PlainTime.prototype.".count))
        if method == "valueOf" { throw typeError("Temporal.PlainTime.prototype.valueOf must not be called. To compare PlainTime values, use Temporal.PlainTime.compare") }
        guard let id = objectID(receiver), case .plainTime(let time) = heap[id].temporal?.value else {
            throw typeError("Temporal.PlainTime.prototype." + (method.hasPrefix("get ") ? String(method.dropFirst(4)) : method) + " called on value that's not a PlainTime")
        }
        if method.hasPrefix("get "), let i = PlainClock.names.firstIndex(of:String(method.dropFirst(4))) {
            return .number(Double(PlainClock.field(time,i)))
        }
        switch method {
        case "equals": return try .bool(time == toPlainTime(a))
        case "with":
            guard let id = objectID(a) else { throw typeError("argument must be an object") }
            switch heap[id].temporal?.value {
            case .plainTime, .civil, .zoned, .partial: throw typeError("argument object must not have calendar or timeZone property")
            default: break
            }
            for forbidden in ["calendar","timeZone"] where try !property(a,Units(forbidden.utf16)).same(.undefined) {
                throw typeError("argument object must not have " + forbidden + " property")
            }
            return try makePlainTime(timeFields(a,replacing:time,options:b))
        case "add","subtract":
            let fields = try durationInput(a)
            let delta = try durationNanoseconds(fields)
            let sum = try BigInteger.from(Double(time)).adding(method == "add" ? delta : delta.negated)
            let (_, remainder) = try TemporalScale.split(sum,by:BigInteger.from(Double(PlainClock.day)))
            return makePlainTime(Int(TemporalScale.number(remainder)))
        case "since","until":
            let difference = try time - toPlainTime(a)
            return try instantDifference(BigInteger.from(Double(method == "since" ? difference : -difference)),options:b,defaultLargest:4)
        case "round":
            guard !a.same(.undefined) else { throw typeError("Temporal.PlainTime.prototype.round requires an options argument") }
            let rounding = try timeRounding(a,plainTime:true,allowDay:false)
            let rounded = try roundedWallTime(time,unit:rounding.unit,quantum:rounding.quantum,mode:rounding.mode)
            return makePlainTime(rounded % PlainClock.day)
        case "toJSON": return .string(Units(PlainClock.format(time,digits:nil,minutePrecision:false).utf16))
        case "toString":
            let (digits,smallest,quantum,mode) = try temporalPrecision(temporalOptions(a),minimum:5)
            let rounded = try roundNanoseconds(BigInteger.from(Double(time)),quantum:quantum,mode:mode,signed:false)
            let text = PlainClock.format(Int(TemporalScale.number(rounded)) % PlainClock.day,digits:digits,minutePrecision:smallest == 5)
            return .string(Units(text.utf16))
        case "toLocaleString":
            let obj = try intlService(.dateTime,name:IntlKind.dateTime.rawValue,receiver:.undefined,args:args,construct:true,dateDefaults:"plainTime")
            guard let id = objectID(obj), let service = heap[id].intlService else { throw InterpreterFault.invalidProgram }
            return try dateOutput(service,start:receiver,end:nil,parts:false)
        default: throw InterpreterFault.invalidProgram
        }
    }
}

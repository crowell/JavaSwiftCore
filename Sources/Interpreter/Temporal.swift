enum TemporalValue {
    case instant(BigInteger)
    case duration([Double])
    case plainTime(Int)
    case civil(TemporalCivil, dateOnly: Bool)
    case zoned(BigInteger, zone: String, calendar: String)
    case partial(TemporalCivil, monthDay: Bool)
}

final class TemporalRecord {
    let value: TemporalValue
    init(_ value: TemporalValue) { self.value = value }
}

let temporalConstructors: Set<String> = ["Temporal.Instant","Temporal.Duration","Temporal.PlainTime","Temporal.PlainDate","Temporal.PlainDateTime","Temporal.ZonedDateTime","Temporal.PlainYearMonth","Temporal.PlainMonthDay"]

let temporalArities: [String:Int] = [
    "Temporal.Instant":1, "Temporal.Instant.prototype.toZonedDateTimeISO":1, "Temporal.Instant.from":1, "Temporal.Instant.compare":2,
    "Temporal.Instant.fromEpochMilliseconds":1, "Temporal.Instant.fromEpochNanoseconds":1,
    "Temporal.Instant.prototype.add":1, "Temporal.Instant.prototype.subtract":1,
    "Temporal.Instant.prototype.equals":1, "Temporal.Instant.prototype.round":1,
    "Temporal.Instant.prototype.since":1, "Temporal.Instant.prototype.until":1,
    "Temporal.PlainTime.from":1, "Temporal.PlainTime.compare":2, "Temporal.PlainTime.prototype.add":1,
    "Temporal.PlainTime.prototype.subtract":1, "Temporal.PlainTime.prototype.with":1, "Temporal.PlainTime.prototype.since":1,
    "Temporal.PlainTime.prototype.until":1, "Temporal.PlainTime.prototype.round":1, "Temporal.PlainTime.prototype.equals":1,
    "Temporal.Duration":0, "Temporal.Duration.from":1, "Temporal.Duration.compare":2,
    "Temporal.Duration.prototype.round":1, "Temporal.Duration.prototype.total":1,
    "Temporal.Duration.prototype.with":1, "Temporal.Duration.prototype.add":1, "Temporal.Duration.prototype.subtract":1
]

extension JavaScriptRealm {
    func installTemporal() {
        let ns = heap.count
        _ = allocate(HeapObject(prototype:prototypes["Object"]))
        heap[global].hidden("Temporal",.object(ns))
        setTag(ns,"Temporal")
        let now = heap.count
        _ = allocate(HeapObject(prototype:prototypes["Object"]))
        heap[now].hidden("instant",builtin("Temporal.Now.instant"))
        heap[now].hidden("timeZoneId",builtin("Temporal.Now.timeZoneId"))
        for method in ["plainTimeISO","plainDateISO","plainDateTimeISO","zonedDateTimeISO"] {
            heap[now].hidden(method,builtin("Temporal.Now."+method))
        }
        setTag(now,"Temporal.Now")
        heap[ns].hidden("Now",.object(now))
        let types: [(String,[String],[String],[String])] = [
            ("Instant", ["toZonedDateTimeISO","equals","round","add","subtract","since","until","toString","toJSON","toLocaleString","valueOf"],
              ["epochMilliseconds","epochNanoseconds"], ["from","compare","fromEpochMilliseconds","fromEpochNanoseconds"]),
            ("PlainTime", ["add","subtract","with","until","since","round","equals","toString","toJSON","toLocaleString","valueOf"],
              PlainClock.names, ["from","compare"]),
            ("Duration", ["with","abs","negated","add","subtract","round","total","toString","toJSON","toLocaleString","valueOf"],
              TemporalScale.fields + ["sign","blank"], ["from","compare"])]
        for (name,methods,getters,statics) in types + TemporalCivil.types {
            let full = "Temporal." + name
            let id = heap.count
            _ = allocate(HeapObject(prototype:prototypes["Object"]))
            prototypes[full] = id
            for key in statics { staticMembers[full,default:[:]][Units(key.utf16)] = builtin(full + "." + key) }
            for key in methods { heap[id].hidden(key,builtin(full + ".prototype." + key)) }
            for key in getters {
                heap[id].hidden(key,.undefined)
                heap[id].accessors[Units(key.utf16)] = Accessor(getter:builtin(full + ".prototype.get " + key))
            }
            heap[id].hidden("constructor",builtin(full))
            heap[ns].hidden(name,builtin(full))
            setTag(id,full)
        }
        if let id = prototypes["Date"] { heap[id].hidden("toTemporalInstant",builtin("Date.prototype.toTemporalInstant")) }
    }

    func temporalObject(_ value: TemporalValue, prototype: Int?) -> Value {
        allocate(HeapObject(slots: .init(temporal:TemporalRecord(value)), prototype:prototype))
    }

    func checkedEpoch(_ epoch: BigInteger) throws -> BigInteger {
        guard epoch.magnitude <= TemporalScale.limit else {
            // Bound diagnostic formatting work for large, already-invalid inputs.
            let literal = epoch.bitCount <= 512 ? epoch.string() + " " : ""
            throw rangeError(literal + "epoch nanoseconds is outside of the supported range for Temporal.Instant")
        }
        return epoch
    }

    func makeInstant(_ epoch: BigInteger) throws -> Value {
        try temporalObject(.instant(checkedEpoch(epoch)),prototype:prototypes["Temporal.Instant"])
    }

    func temporalConstructor(_ name: String, _ args: [Value], newTarget: Value) throws -> Value {
        let short = String(name.dropFirst("Temporal.".count))
        guard !newTarget.same(.undefined) else { throw typeError("calling " + short + " constructor without new is invalid") }
        let record: TemporalValue
        if TemporalCivil.constructors.contains(name) {
            record = try civilConstructor(name,args)
        } else if name == "Temporal.Instant" { record = try .instant(checkedEpoch(coerceBigInt(args.first ?? .undefined))) }
        else if name == "Temporal.PlainTime" {
            var fields = [Double](repeating:0,count:6)
            for i in 0..<min(fields.count,args.count) where !args[i].same(.undefined) { fields[i] = try timeInteger(args[i]) }
            record = try .plainTime(timeFromFields(fields,constrain:false))
        } else {
            var fields = [Double](repeating:0,count:10)
            for i in 0..<min(fields.count,args.count) where !args[i].same(.undefined) { fields[i] = try durationInteger(args[i]) }
            try validateDuration(fields)
            record = .duration(fields)
        }
        return try temporalObject(record,prototype:constructorPrototype(newTarget,default:name))
    }

    func instantInput(_ v: Value) throws -> BigInteger {
        if let id = objectID(v) {
            switch heap[id].temporal?.value {
            case .instant(let n), .zoned(let n,_,_): return n
            default: break
            }
        }
        if objectID(v) == nil {
            guard case .string = v else { throw typeError("can only convert to Instant from object or string values") }
        }
        guard case .string(let units) = try primitive(v,preferString:true) else { throw typeError("Temporal.Instant string expected") }
        var parser = InstantStringParser(units)
        guard let n = try parser.parse() else { throw rangeError("'" + String(decoding:units,as:UTF16.self) + "' is not a valid Temporal.Instant string") }
        return try checkedEpoch(n)
    }

    func temporalMethod(_ name: String, _ receiver: Value, _ args: [Value]) throws -> Value {
        let a = args.first ?? .undefined, b = args.count > 1 ? args[1] : .undefined
        if name.hasPrefix("Temporal.Now.") && name.hasSuffix("ISO") {
            let zone = try a.same(.undefined) ? HostDateFormat.zone(nil) : temporalZone(a)
            let now = DateHost.secondsSinceEpoch, sec = now.rounded(.down)
            let ns = try BigInteger.from(sec).times(TemporalScale.second).adding(BigInteger.from(((now-sec)*1e9).rounded(.down)))
            if name == "Temporal.Now.zonedDateTimeISO" { return temporalObject(.zoned(ns,zone:zone,calendar:"iso8601"),prototype:prototypes["Temporal.ZonedDateTime"]) }
            let local = try localCivil(ns,zone:zone,calendar:"iso8601")
            if name == "Temporal.Now.plainTimeISO" { return makePlainTime(local.time) }
            return makeCivil(local,dateOnly:name == "Temporal.Now.plainDateISO")
        }
        if name.hasPrefix("Temporal.PlainTime.") { return try plainTimeMethod(name,receiver,args) }
        if name.hasPrefix("Temporal.PlainYearMonth.") || name.hasPrefix("Temporal.PlainMonthDay.") { return try partialDateMethod(name,receiver,args) }
        if name.hasPrefix("Temporal.PlainDate") || name.hasPrefix("Temporal.ZonedDateTime.") { return try civilMethod(name,receiver,args) }
        switch name {
        case "Date.prototype.toTemporalInstant":
            guard let id = objectID(receiver), let time = heap[id].dateValue else { throw typeError("Receiver must be a Date object") }
            guard time.isFinite else { throw rangeError("Invalid Date") }
            return try makeInstant(BigInteger.from(time).times(TemporalScale.millisecond))
        case "Temporal.Now.instant":
            let t = DateHost.secondsSinceEpoch, whole = t.rounded(.down)
            return try makeInstant(BigInteger.from(whole).times(TemporalScale.second).adding(BigInteger.from(((t-whole)*1e9).rounded(.down))))
        case "Temporal.Now.timeZoneId": return try .string(Units(HostDateFormat.zone(nil).utf16))
        case "Temporal.Instant.from": return try makeInstant(instantInput(a))
        case "Temporal.Instant.compare":
            let x = try instantInput(a), y = try instantInput(b)
            return .number(x < y ? -1 : x == y ? 0 : 1)
        case "Temporal.Instant.fromEpochNanoseconds": return try makeInstant(coerceBigInt(a))
        case "Temporal.Instant.fromEpochMilliseconds":
            let n = try numberValue(a)
            guard n.isFinite, n.rounded(.towardZero) == n else { throw rangeError(numberText(n) + " is not a valid integer number of epoch milliseconds") }
            return try makeInstant(BigInteger.from(n).times(TemporalScale.millisecond))
        case "Temporal.Duration.compare":
            let left = try durationInput(a), right = try durationInput(b)
            let options = try temporalOptions(args.count > 2 ? args[2] : .undefined)
            let relative = try temporalOption(options,"relativeTo")
            if let anchor = try relativeAnchor(relative) {
                if left == right { return .number(0) }
                let calendarCount = anchor.zone == nil ? 3 : 4
                if left.prefix(calendarCount).allSatisfy({ $0 == 0 }) && right.prefix(calendarCount).allSatisfy({ $0 == 0 }) {
                    let x = try durationNanoseconds(left), y = try durationNanoseconds(right)
                    return .number(x < y ? -1 : x > y ? 1 : 0)
                }
                let x = try advanceRelative(anchor,fields:left).epoch, y = try advanceRelative(anchor,fields:right).epoch
                return .number(x < y ? -1 : x > y ? 1 : 0)
            }
            if left == right { return .number(0) }
            guard (left.prefix(3) + right.prefix(3)).allSatisfy({ $0 == 0 }) else { throw rangeError("Calendar units require a relativeTo option") }
            let x = try durationNanoseconds(left), y = try durationNanoseconds(right)
            return .number(x < y ? -1 : x > y ? 1 : 0)
        case "Temporal.Duration.from": return try temporalObject(.duration(durationInput(a)),prototype:prototypes["Temporal.Duration"])
        default: break
        }
        let method = String(name.split(separator:".").last ?? "")
        if method == "valueOf" {
            let kind = name.hasPrefix("Temporal.Instant.") ? "Instant" : "Duration"
            throw typeError("Temporal." + kind + ".prototype.valueOf must not be called. To compare " + kind + " values, use Temporal." + kind + ".compare")
        }
        guard let id = objectID(receiver), let record = heap[id].temporal else { throw typeError("Invalid receiver for " + name) }
        switch record.value {
        case .duration(let fields) where name.hasPrefix("Temporal.Duration."):
            if method == "toLocaleString" {
                let obj = try intlService(.duration,name:IntlKind.duration.rawValue,receiver:.undefined,args:args,construct:true)
                guard let id = objectID(obj), let service = heap[id].intlService else { throw InterpreterFault.invalidProgram }
                var bag = HeapObject()
                for (i,key) in TemporalScale.fields.enumerated() { bag.hidden(key,.number(fields[i])) }
                return try durationOutput(service,input:allocate(bag),parts:false)
            }
            return try durationMethod(method,fields:fields, argument:a)
        case .instant(let n) where name.hasPrefix("Temporal.Instant."):
            switch method {
            case "toZonedDateTimeISO": return try temporalObject(.zoned(n,zone:temporalZone(a),calendar:"iso8601"),prototype:prototypes["Temporal.ZonedDateTime"])
            case "toLocaleString":
                let obj = try intlService(.dateTime,name:IntlKind.dateTime.rawValue,receiver:.undefined,args:args,construct:true,dateDefaults:"all")
                guard let id = objectID(obj), let service = heap[id].intlService else { throw InterpreterFault.invalidProgram }
                return try dateOutput(service,start:receiver,end:nil,parts:false)
            case "get epochNanoseconds": return .bigint(n)
            case "get epochMilliseconds": return try .number(TemporalScale.number(TemporalScale.split(n,by:TemporalScale.millisecond).0))
            case "equals": return try .bool(n == instantInput(a))
            case "round": return try makeInstant(roundedInstant(n, options:a))
            case "toString","toJSON": return try .string(Units(formatInstant(n, options:method == "toJSON" ? .undefined : a).utf16))
            case "add","subtract":
                let fields = try durationInput(a)
                if let index = fields[..<4].firstIndex(where: { $0 != 0 }) {
                    throw rangeError("Adding " + TemporalScale.fields[index] + " not supported by Temporal.Instant. Try Temporal.ZonedDateTime instead")
                }
                let delta = try durationNanoseconds(fields)
                return try makeInstant(n.adding(method == "subtract" ? delta.negated : delta))
            case "since","until":
                let other = try instantInput(a)
                let delta = try (method == "since" ? n : other).adding((method == "since" ? other : n).negated)
                return try instantDifference(delta, options:b)
            default: throw InterpreterFault.invalidProgram
            }
        default: throw typeError("Invalid receiver for " + name)
        }
    }
}

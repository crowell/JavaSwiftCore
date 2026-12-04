struct DurationAnchor {
    let date: TemporalCivil
    let epoch: BigInteger
    let zone: String?
}

extension JavaScriptRealm {
    func relativeAnchor(_ value: Value) throws -> DurationAnchor? {
        if value.same(.undefined) { return nil }
        var zoned = false
        if let id = objectID(value) {
            switch heap[id].temporal?.value {
            case .zoned: zoned = true
            case .civil: break
            default:
                let bag = try prepareCivilFields(value,base:nil,dateOnly:false,includeOffset:true,readZone:true)
                let date = try resolveCivilFields(bag,partial:false,dateOnly:bag.zone == nil,constrain:true)
                if let zone = bag.zone {
                    let offset = try parseTemporalOffset(bag.offset)
                    let n = try resolveCivil(date,zone:zone,offset:offset,policy:"reject")
                    return try DurationAnchor(date:localCivil(n,zone:zone,calendar:date.calendar),epoch:n,zone:zone)
                }
                return try DurationAnchor(date:date,epoch:date.coordinate(),zone:nil)
            }
        } else if case .string(let s) = value {
            // A bracket without a key/value pair denotes a time zone.
            zoned = s.split(separator:91).dropFirst().contains { part in !part.prefix { $0 != 93 }.contains(61) }
        }
        if zoned {
            let (epoch,zone,calendar) = try toZoned(value)
            return try DurationAnchor(date:localCivil(epoch,zone:zone,calendar:calendar),epoch:epoch,zone:zone)
        }
        let civil = try toCivil(value,dateOnly:true)
        return try DurationAnchor(date:civil,epoch:civil.coordinate(),zone:nil)
    }

    func advanceRelative(_ start: DurationAnchor, fields: [Double]) throws -> DurationAnchor {
        if fields.allSatisfy({ $0 == 0 }) { return start }
        var dateFields = fields, clockFields = fields
        for i in 4..<10 { dateFields[i] = 0 }
        for i in 0..<4 { clockFields[i] = 0 }
        let date = try shiftedDate(start.date,duration:dateFields,dateOnly:false,constrain:true)
        let base: BigInteger
        if date == start.date { base = start.epoch }
        else if let zone = start.zone { base = try resolveCivil(date,zone:zone) }
        else { base = try date.coordinate() }
        let epoch = try base.adding(durationNanoseconds(clockFields))
        if let zone = start.zone {
            _ = try checkedEpoch(epoch)
            return try DurationAnchor(date:localCivil(epoch,zone:zone,calendar:date.calendar),epoch:epoch,zone:zone)
        }
        let (day,clock) = try TemporalScale.split(epoch,by:BigInteger.from(Double(PlainClock.day)))
        let result = try checkedCivil(TemporalScale.number(day),time:Int(TemporalScale.number(clock)),calendar:date.calendar,dateOnly:false)
        return DurationAnchor(date:result,epoch:epoch,zone:nil)
    }

    func relativeTotal(_ start: DurationAnchor, fields: [Double], unit: Int) throws -> Double {
        let end = try advanceRelative(start,fields:fields)
        let difference = try end.epoch.adding(start.epoch.negated)
        if difference.isZero {
            if start.zone != nil && unit <= 3 {
                var oneUnit = [Double](repeating:0,count:10)
                oneUnit[unit] = 1
                _ = try advanceRelative(start,fields:oneUnit)
            }
            return 0
        }
        if unit >= 4 {
            return try TemporalScale.ratio(difference,BigInteger.from(TemporalScale.factors[unit]))
        }
        let options = DifferenceOptions(largest:unit,smallest:unit,step:1,mode:"trunc")
        let whole = try calendarDifference(from:start.date,to:end.date,start:start.epoch,finish:end.epoch,zone:start.zone,since:false,options:options)
        guard let id = objectID(whole),case .duration(var span) = heap[id].temporal?.value else { throw InterpreterFault.invalidProgram }
        let base = try advanceRelative(start,fields:span), n = span[unit]
        if base.epoch == end.epoch { return n }
        span[unit] += difference.negative ? -1 : 1
        let bound = try advanceRelative(start,fields:span)
        let rest = try end.epoch.adding(base.epoch.negated)
        let interval = try bound.epoch.adding(base.epoch.negated).magnitude
        guard !interval.isZero else { throw rangeError("invalid relative interval") }
        return try TemporalScale.ratio(BigInteger.from(n).times(interval).adding(rest),interval)
    }
}

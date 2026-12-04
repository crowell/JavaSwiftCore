extension JavaScriptRealm {
    func sameZone(_ a: String, _ b: String) -> Bool {
        func primary(_ name: String) -> String {
            let id = LocaleData.keywordAliases["tz:"+name.lowercased()] ?? name
            return id == "gmt" ? "utc" : id
        }
        return a == b || primary(a) == primary(b)
    }

    // Whole months and days are counted on the calendar. Measure the
    // remainder between the actual instants at the two wall-clock boundaries.
    func calendarDifference(from first: TemporalCivil, to last: TemporalCivil, start: BigInteger,
                            finish: BigInteger, zone: String?, since: Bool, options: DifferenceOptions) throws -> Value {
        var result = [Double](repeating:0,count:10)
        if start == finish { return temporalObject(.duration(result),prototype:prototypes["Temporal.Duration"]) }
        let direction = start < finish ? 1 : -1
        let monthsRequested = options.largest < 2
        let regional = RegionalCalendar.usesLunisolarArithmetic(first.calendar) ? RegionalCalendar(first.calendar) : nil
        var monthBase = first
        func addYears(_ count: Int) throws -> TemporalCivil {
            if count == 0 { return first }
            var duration = [Double](repeating:0,count:10)
            duration[0] = Double(count)
            return try shiftedDate(first,duration:duration,dateOnly:false,constrain:true)
        }
        func instant(_ date: TemporalCivil, checkResult: Bool = true) throws -> BigInteger {
            if date == first { return start }
            if let zone { return try resolveCivil(date,zone:zone,checkResult:checkResult) }
            return try date.coordinate()
        }
        func overshoots(_ value: BigInteger) -> Bool { direction > 0 ? value > finish : value < finish }
        func addMonths(_ count: Int) throws -> TemporalCivil {
            if count == 0 { return monthBase }
            var duration = [Double](repeating:0,count:10)
            duration[1] = Double(count)
            return try shiftedDate(monthBase,duration:duration,dateOnly:false,constrain:true)
        }
        func addDays(_ count: Int, to base: TemporalCivil) throws -> TemporalCivil {
            TemporalCivil(day:base.day + count,time:base.time,calendar:base.calendar)
        }
        func round(_ count: Int, unitSize: Int, at position: (Int) throws -> TemporalCivil) throws -> Int {
            let size = Int(options.step) * unitSize
            let trunc = count / size * size
            let base = try instant(position(trunc))
            let exact = base == finish
            if exact && !(options.smallest < 2 && options.step > 1) { return trunc }
            let next = trunc + direction * size
            let nextDate = try position(next)
            _ = try checkedCivil(Double(nextDate.day),time:nextDate.time,calendar:nextDate.calendar,dateOnly:false)
            let limit = try instant(nextDate)
            if exact || options.mode == "trunc" { return trunc }
            let positive = since ? direction < 0 : direction > 0
            switch options.mode {
            case "ceil": return positive ? next : trunc
            case "floor": return positive ? trunc : next
            case "expand": return next
            default: break
            }
            let lhs = try finish.adding(base.negated).magnitude
            let rhs = try limit.adding(finish.negated).magnitude
            if lhs != rhs { return lhs > rhs ? next : trunc }
            switch options.mode {
            case "halfCeil": return positive ? next : trunc
            case "halfFloor": return positive ? trunc : next
            case "halfEven": return (trunc / size).isMultiple(of:2) ? trunc : next
            case "halfExpand": return next
            default: return trunc
            }
        }

        // Choose the last civil date that can use the starting clock time
        // without passing the end instant. A skipped date can need two steps.
        var endDate = last
        if zone != nil, first.day != last.day {
            let wallCorrection = direction > 0 ? first.time > last.time : first.time < last.time
            var day = last.day - (wallCorrection ? direction : 0)
            var candidate = TemporalCivil(day:day,time:first.time,calendar:last.calendar)
            if try overshoots(instant(candidate,checkResult:false)) {
                day -= direction
                candidate = TemporalCivil(day:day,time:first.time,calendar:last.calendar)
            }
            endDate = candidate
        }
        func anniversaryOvershoots(_ date: TemporalCivil) throws -> Bool {
            if zone == nil || first.day == last.day { return try overshoots(instant(date,checkResult:false)) }
            return direction > 0 ? (date.day,date.time) > (endDate.day,endDate.time) : (date.day,date.time) < (endDate.day,endDate.time)
        }

        var months = 0, anchor = first
        var years = 0
        if monthsRequested, let cal = regional {
            guard let left = cal.fields(on:first.day), let right = cal.fields(on:endDate.day) else { throw rangeError("calendar date is out of range") }
            if options.largest == 0 {
                years = right.year-left.year
                if years != 0 {
                    let anniversary = try addYears(years)
                    guard let projected = cal.fields(on:anniversary.day) else { throw rangeError("calendar date is out of range") }
                    // Compare the original month code before constraining it into the
                    // target year. A leap month sorts after its ordinary month.
                    func codeOrder(_ code: Int) -> Int { abs(code)*2 + (code < 0 ? 1 : 0) }
                    let raw = (codeOrder(left.code),left.day,first.time)
                    let target = (codeOrder(right.code),right.day,endDate.time)
                    let ordinal = (projected.month,left.day,first.time)
                    let targetOrdinal = (right.month,right.day,endDate.time)
                    if direction > 0 ? raw > target || ordinal > targetOrdinal : raw < target || ordinal < targetOrdinal {
                        years -= direction
                    }
                }
                monthBase = try addYears(years)
            }
            guard let base = cal.fields(on:monthBase.day),
                  let count = try cal.monthsBetween(monthBase.day-base.day+1,endDate.day-right.day+1,poll:pollNativeTraversal) else { throw rangeError("calendar date is out of range") }
            months = count
            let anniversary = TemporalCivil(day:endDate.day-right.day+left.day,time:monthBase.time,calendar:first.calendar)
            if try anniversaryOvershoots(anniversary) { months -= direction }
            anchor = try addMonths(months)
        } else if monthsRequested {
            let a = first.fields, b = endDate.fields
            months = Int((b[0]-a[0])*12 + b[1]-a[1])
            // The unadjusted anniversary can precede the first representable
            // date, even when both operands and the final duration are valid.
            // Compare its ISO day and instant before constructing the anchor.
            // A rounding window in months or years ends on the constrained
            // anniversary. An exact difference in days keeps the excess days.
            let day = options.smallest < 2 ? min(a[2],TemporalCivil.monthLength(b[0],b[1])) : a[2]
            let anniversary = TemporalCivil(day:Int(TemporalCivil.days(b[0],b[1],day)),time:first.time,calendar:first.calendar)
            if try anniversaryOvershoots(anniversary) { months -= direction }
            anchor = try addMonths(months)
        }
        let unroundedMonths = months
        if options.smallest < 2 {
            if regional != nil && options.smallest == 0 {
                years = try round(years,unitSize:1,at:addYears)
                months = 0
            } else if regional != nil {
                months = try round(months,unitSize:1,at:addMonths)
            } else if options.largest == 0 && options.smallest == 1 {
                let yearMonths = months / 12 * 12
                months = try yearMonths + round(months - yearMonths,unitSize:1) { try addMonths(yearMonths + $0) }
            } else {
                months = try round(months,unitSize:options.smallest == 0 ? 12 : 1,at:addMonths)
            }
        } else {
            var days = endDate.day - anchor.day
            var wall = try addDays(days,to:anchor)
            var boundary = try instant(wall,checkResult:false)
            if overshoots(boundary) {
                days -= direction; wall = try addDays(days,to:anchor); boundary = try instant(wall)
            }
            if options.smallest <= 3 {
                if options.smallest == 3 && zone == nil {
                    let delta = try finish.adding(instant(anchor).negated)
                    let day = try BigInteger.from(Double(PlainClock.day))
                    let quantum = try day.times(BigInteger.from(options.step))
                    let rounded = try roundNanoseconds(since ? delta.negated : delta,by:quantum,mode:options.mode,signed:true)
                    let (count, _) = try TemporalScale.split(since ? rounded.negated : rounded, by:day)
                    days = Int(TemporalScale.number(count))
                } else {
                    days = try round(days,unitSize:options.smallest == 2 ? 7 : 1) { try addDays($0,to:anchor) }
                }
            } else if zone == nil {
                let delta = try finish.adding(instant(anchor).negated)
                let quantum = options.step * TemporalScale.factors[options.smallest]
                let rounded = try roundNanoseconds(since ? delta.negated : delta, quantum:quantum, mode:options.mode, signed:true)
                result = try balanceDuration(since ? rounded.negated : rounded,from:3)
                days = Int(result[3])
            } else {
                let delta = try finish.adding(boundary.negated)
                let ns = try roundNanoseconds(since ? delta.negated : delta,quantum:options.step * TemporalScale.factors[options.smallest],mode:options.mode,signed:true)
                var remainder = since ? ns.negated : ns
                if !remainder.isZero && remainder != delta {
                    let next = try instant(addDays(direction,to:wall))
                    let dayLength = try next.adding(boundary.negated)
                    if remainder.magnitude >= dayLength.magnitude {
                        days += direction
                        let beyond = try remainder.adding(dayLength.negated)
                        let rounded = try roundNanoseconds(since ? beyond.negated : beyond,quantum:options.step * TemporalScale.factors[options.smallest],mode:options.mode,signed:true)
                        remainder = since ? rounded.negated : rounded
                    }
                }
                result = try balanceDuration(remainder,from:4)
            }
            // A sub-day carry can finish the month (or year) at the next calendar boundary.
            if monthsRequested, options.smallest > 3, abs(days) >= 28,
               days != last.day - anchor.day {
                let nextMonth = try addMonths(months + direction)
                let width = nextMonth.day - anchor.day
                if abs(days) >= abs(width) {
                    months += direction
                    days -= width
                }
            }
            if options.largest == 2 || options.smallest == 2 { result[2] = Double(days/7); days %= 7 }
            result[3] = Double(days)
        }
        if options.largest == 0 {
            if regional != nil {
                if months != unroundedMonths, abs(months) >= 12, try addMonths(months).day == addYears(years+direction).day {
                    years += direction; months = 0
                }
                result[0] = Double(years)
            } else { result[0] = Double(months/12); months %= 12 }
        }
        result[1] = Double(months)
        if since { result = result.map { $0 == 0 ? 0 : -$0 } }
        return temporalObject(.duration(result),prototype:prototypes["Temporal.Duration"])
    }
}

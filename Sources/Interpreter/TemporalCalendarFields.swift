extension JavaScriptRealm {
    private func months(in year: Int, calendar: RegionalCalendar) -> [RegionalCalendar.Month]? {
        if let cached = calendarYearMonths, cached.name == calendar.name, cached.year == year { return cached.months }
        guard let months = calendar.months(in:year) else { return nil }
        calendarYearMonths = (calendar.name,year,months)
        return months
    }

    func calendarHasEra(_ calendar: String) -> Bool {
        calendar != "iso8601" && calendar != "chinese" && calendar != "dangi"
    }

    func calendarYear(_ name: String, year: Double?, era: String?, eraYear: Double?) throws -> Double? {
        guard era != nil || eraYear != nil else { return year }
        guard let era, let eraYear else { throw typeError("era and eraYear must be specified together") }
        let resolved: Double
        switch (name,era) {
        case ("japanese","ce"), ("gregory","ce"), ("roc","roc"),
             ("coptic","am"), ("ethiopic","am"), ("ethioaa","aa"), ("hebrew","am"),
             ("indian","shaka"), ("persian","ap"): resolved = eraYear
        case ("japanese","bce"), ("gregory","bce"), ("roc","broc"): resolved = 1-eraYear
        case ("buddhist","be"): resolved = eraYear-543
        case ("japanese",_):
            guard let start = RegionalCalendar.japaneseEras.first(where:{ $0.name == era }) else { throw rangeError("invalid era for calendar") }
            resolved = Double(start.year-1) + eraYear
        default:
            guard name.hasPrefix("islamic") && era == "ah" else { throw rangeError("invalid era for calendar") }
            resolved = eraYear
        }
        guard year == nil || year == resolved else { throw rangeError("year is inconsistent with era and eraYear") }
        return resolved
    }

    func regionalDate(_ bag: CivilFields, partial: Bool, dateOnly: Bool, constrain: Bool, yearMonth: Bool = false) throws -> TemporalCivil {
        let seen = bag.supplied, cal = bag.calendar
        let inherited = partial && bag.era == nil && bag.eraYear == nil
        let numericYear = seen.contains("year") || inherited ? bag.date[0] : nil
        guard let year = try calendarYear(cal,year:numericYear,era:bag.era,eraYear:bag.eraYear) else { throw typeError("year property must be present") }
        guard partial || seen.contains("day") else { throw typeError("day property must be present") }
        guard partial || seen.contains("month") || bag.monthCode != nil else { throw typeError("month or monthCode is required") }
        let time = try timeFromFields(bag.clock,constrain:constrain)
        if cal == "gregory" || (cal == "japanese" && (bag.era == "ce" || bag.era == "bce")) {
            let month = bag.monthCode ?? bag.date[1]
            if let code = bag.monthCode, !(1...12).contains(code) || seen.contains("month") && code != bag.date[1] {
                throw rangeError("invalid or inconsistent monthCode")
            }
            let fields = [year,month,bag.date[2]]
            if yearMonth { return try yearMonthFields(fields,calendar:cal,constrain:constrain) }
            return try civilFields(fields,time:time,calendar:cal,dateOnly:dateOnly,constrain:constrain)
        }
        guard let calendar = RegionalCalendar(cal), let y = Int(exactly:year), let months = months(in:y,calendar:calendar),
              !months.isEmpty else { throw rangeError("calendar date is out of range") }
        let target: RegionalCalendar.Month
        var constrainedLeapMonthLength: Int?
        if let code = bag.monthCode {
            if cal == "hebrew" && code < 0 && code != -5 { throw rangeError("invalid Hebrew leap month") }
            var index = months.firstIndex(where:{ Double($0.code) == code })
            if index == nil, code < 0, calendar.lunisolar, constrain {
                index = months.firstIndex(where:{ Double($0.code) == (cal == "hebrew" ? -code+1 : -code) })
                // ICU constrains an absent Chinese leap month to the regular
                // month, but regulates its day using the following ordinal month.
                if (cal == "chinese" || cal == "dangi"), let index {
                    if index + 1 < months.count { constrainedLeapMonthLength = months[index+1].length }
                    else { constrainedLeapMonthLength = self.months(in:y+1,calendar:calendar)?.first?.length }
                }
            }
            guard let index, !seen.contains("month") || bag.date[1] == Double(index+1) else { throw rangeError("invalid or inconsistent monthCode") }
            target = months[index]
        } else {
            let n = min(Double(months.count),max(1,bag.date[1]))
            guard constrain || n == bag.date[1] else { throw rangeError("month is out of range for this calendar") }
            target = months[Int(n)-1]
        }
        let d = min(Double(constrainedLeapMonthLength ?? target.length),max(1,bag.date[2]))
        guard constrain || d == bag.date[2] else { throw rangeError("day is out of range for this calendar") }
        if yearMonth {
            let date = TemporalCivil(day:target.start + Int(d)-1,time:0,calendar:cal)
            return try yearMonthFields(date.fields,calendar:cal,constrain:false)
        }
        return try checkedCivil(Double(target.start) + d - 1,time:time,calendar:cal,dateOnly:dateOnly)
    }
}

extension JavaScriptRealm {
    // Calendar reference years agree with the ICU4X month-day tables used by
    // the pinned WebKit release. Leap-month codes are represented by a negative number.
    func referenceMonthDay(calendar: String, code: Double, day: Double, constrain: Bool) throws -> TemporalCivil {
        guard let n = Int(exactly:abs(code)), (1...13).contains(n) else { throw rangeError("invalid monthCode") }
        let long = day > 29
        var target = code
        let year: Int
        switch calendar {
        case "chinese","dangi":
            guard n <= 12 else { throw rangeError("invalid monthCode") }
            let leapYears = long ? [0,0,1955,1944,1952,1941,1938,0,0,0,0,0]
                                 : [0,1947,1966,1963,1971,1960,1968,1957,2014,1984,2033,0]
            if code < 0 && leapYears[n-1] != 0 { year = leapYears[n-1] }
            else {
                if code < 0 {
                    guard constrain else { throw rangeError("leap month unavailable for reference date") }
                    target = -code
                }
                let years = [1970,1972,calendar == "dangi" ? 1968 : 1966,1970,1972,1971,1972,1971,1972,1972,1969,1971]
                year = long ? years[n-1] : n == 12 || (n == 11 && day > 26) ? 1971 : 1972
            }
        case "hebrew":
            guard (1...12).contains(n), code > 0 || code == -5 else { throw rangeError("invalid Hebrew monthCode") }
            year = code == -5 ? 5730 : n == 1 || ((n == 2 || n == 3) && !long) || (n == 4 && day <= 26) ? 5733 : 5732
        case "coptic","ethiopic","ethioaa":
            guard code > 0 else { throw rangeError("leap month invalid for calendar") }
            let offset = calendar == "coptic" ? 0 : calendar == "ethiopic" ? 276 : 5776
            year = offset + (n < 4 || (n == 4 && day <= 22) ? 1689 : n == 13 && day >= 6 ? 1687 : 1688)
        case "persian","indian":
            guard code > 0 else { throw rangeError("leap month invalid for calendar") }
            let anchor = calendar == "persian" ? 1351 : 1894
            year = n < 10 || (n == 10 && day <= 10) ? anchor : anchor-1
        case "islamic-civil","islamic-tbla","islamic","islamic-umalqura","islamic-rgsa":
            guard n <= 12, code > 0 else { throw rangeError("invalid monthCode for calendar") }
            if n == 12 { year = long ? 1390 : 1391 }
            else if n == 11 { year = day < (calendar == "islamic-tbla" ? 27 : 26) ? 1392 : 1391 }
            else if !long || calendar == "islamic-civil" || calendar == "islamic-tbla" { year = 1392 }
            else { year = [1392,1390,1391,1392,1391,1392,1389,1392,1392,1390][n-1] }
        default:
            guard n <= 12, code > 0 else { throw rangeError("invalid monthCode for calendar") }
            year = calendar == "roc" ? 61 : 1972
        }
        var bag = CivilFields(calendar:calendar,date:[Double(year),0,day],clock:Array(repeating:0,count:6))
        bag.supplied = ["year","day","monthCode"]
        bag.monthCode = target
        return try regionalDate(bag,partial:false,dateOnly:true,constrain:constrain)
    }
}

extension JavaScriptRealm {
    func shiftedRegionalDay(_ civil: TemporalCivil, years: Double, months: Double, constrain: Bool) throws -> Int {
        guard let cal = RegionalCalendar(civil.calendar), let f = cal.fields(on:civil.day) else { throw rangeError("calendar date is out of range") }
        var start = civil.day-f.day+1
        if years != 0 {
            var bag = CivilFields(calendar:civil.calendar,date:[Double(f.year)+years,0,1],clock:Array(repeating:0,count:6))
            bag.monthCode = Double(f.code)
            bag.supplied = ["year","monthCode","day"]
            start = try regionalDate(bag,partial:false,dateOnly:true,constrain:constrain).day
        }
        guard let n = Int(exactly:months), let target = try cal.moveMonths(n,from:start,poll:pollNativeTraversal),
              (-100_000_400...100_000_400).contains(target),
              let result = cal.fields(on:target) else { throw rangeError("calendar date is out of range") }
        let day = min(f.day,result.daysInMonth)
        guard constrain || day == f.day else { throw rangeError("day is out of range for this calendar") }
        return target + day - 1
    }
}

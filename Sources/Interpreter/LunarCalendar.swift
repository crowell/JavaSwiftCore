import Foundation

// Calendar.dateComponents clamps some astronomical dates to the beginning
// of the Julian day system. The host's ICU date formatter retains the full
// Temporal range and also distinguishes intercalary months in its pattern.
struct LunarCalendar {
    private let formatter: DateFormatter

    init(_ calendar: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX@calendar=" + calendar)
        formatter.timeZone = TimeZone(secondsFromGMT:0)
        formatter.dateFormat = "r'|'M'|'d'|'D"
        self.formatter = formatter
    }

    private struct Components {
        let year: Int, code: Int, day: Int, ordinalDay: Int
    }

    private func components(_ day: Int) -> Components? {
        guard (-100_002_000...100_002_000).contains(day) else { return nil }
        let date = Date(timeIntervalSince1970:Double(day)*86_400)
        let parts = formatter.string(from:date).split(separator:"|")
        guard parts.count == 4, let year = Int(parts[0]), let d = Int(parts[2]), let ordinal = Int(parts[3]),
              (1...30).contains(d), (1...390).contains(ordinal) else { return nil }
        let leap = parts[1].hasSuffix("bis")
        guard let month = Int(leap ? parts[1].dropLast(3) : parts[1]), (1...12).contains(month) else { return nil }
        return Components(year:year,code:leap ? -month : month,day:d,ordinalDay:ordinal)
    }

    private func months(start: Int, year: Int) -> [RegionalCalendar.Month]? {
        var result: [RegionalCalendar.Month] = []
        var first = start
        for _ in 0..<13 {
            guard let field = components(first), field.day == 1 else { return nil }
            if field.year != year { break }
            // The 30th day after a lunar month starts lies in the next month.
            guard let following = components(first+30) else { return nil }
            let length = 31-following.day
            guard (29...30).contains(length) else { return nil }
            result.append(.init(start:first,code:field.code,length:length))
            first += length
        }
        return (12...13).contains(result.count) ? result : nil
    }

    func months(in year: Int) -> [RegionalCalendar.Month]? {
        let midyear = TemporalCivil.days(Double(year),7,1)
        guard let mid = Int(exactly:midyear), let sample = components(mid), sample.year == year else { return nil }
        return months(start:mid-sample.ordinalDay+1,year:year)
    }

    func fields(on day: Int) -> RegionalCalendar.Fields? {
        guard let sample = components(day), let year = months(start:day-sample.ordinalDay+1,year:sample.year),
              let month = year.firstIndex(where:{ $0.start == day-sample.day+1 }) else { return nil }
        return .init(year:sample.year,month:month+1,code:sample.code,day:sample.day,era:nil,eraYear:nil,
                     daysInYear:year.reduce(0){ $0+$1.length },daysInMonth:year[month].length,
                     monthsInYear:year.count,leap:year.count == 13)
    }

    func adjacentMonth(from day: Int, direction: Int) -> Int? {
        let probe = direction > 0 ? day + 30 : day - 1
        guard let result = components(probe) else { return nil }
        let next = probe - result.day + 1
        return (29...30).contains(abs(next-day)) ? next : nil
    }
}

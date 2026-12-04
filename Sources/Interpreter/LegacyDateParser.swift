// WebKit's non-ISO date forms include RFC-style dates and local slash dates.
struct LegacyDateParser {
    let text: Units
    private var index = 0

    init(text: Units) { self.text = text }

    private var next: UInt16? { index < text.count ? text[index] : nil }

    private mutating func take(_ c: UInt16) -> Bool {
        guard next == c else { return false }
        index += 1
        return true
    }

    private func space(_ c: UInt16) -> Bool { c == 32 || (9...13).contains(c) }
    private func digit(_ c: UInt16) -> Bool { (48...57).contains(c) }

    private mutating func skipTrivia() {
        while let c = next {
            if space(c) { index += 1; continue }
            guard take(40) else { break }
            var depth = 1
            while let c = next, depth > 0 {
                index += 1
                if c == 40 { depth += 1 }
                if c == 41 { depth -= 1 }
            }
        }
    }

    private mutating func integer() -> Int? {
        let start = index
        while let c = next, space(c) { index += 1 }
        let negative = take(45)
        if !negative { _ = take(43) }
        guard let first = next, digit(first) else { index = start; return nil }
        var value = 0
        while let c = next, digit(c) {
            value = value * 10 + Int(c - 48)
            if value >= 2_147_483_647 { index = start; return nil }
            index += 1
        }
        return negative ? -value : value
    }

    private func month(at start: Int) -> Int? {
        guard text.count - start >= 3 else { return nil }
        let name = String(decoding: text[start..<start+3], as: UTF16.self).lowercased()
        return Self.months.firstIndex(of: name)
    }

    private static let months = JSCalendar.months.map { $0.lowercased() }
    private static let zones = [("ut",0),("gmt",0),("est",-300),("edt",-240),("cst",-360),
                                ("cdt",-300),("mst",-420),("mdt",-360),("pst",-480),("pdt",-420)]

    private mutating func word(_ value: String) -> Bool {
        let bytes = value.utf8
        guard text.count - index >= bytes.count else { return false }
        for (n, byte) in bytes.enumerated() where (text[index+n] | 32) != UInt16(byte) { return false }
        index += bytes.count
        return true
    }

    mutating func parse() -> Double {
        skipTrivia()
        var start = index, monthIndex: Int?
        while let c = next, !digit(c) {
            if space(c) || c == 40 {
                if index - start >= 3 { monthIndex = month(at: start) }
                skipTrivia()
                start = index
            } else { index += 1 }
        }
        if monthIndex == nil && index != start { monthIndex = month(at: start) }
        guard var day = integer() else { return .nan }
        var year: Int?
        if day > 31 {
            guard take(47), let m = integer(), take(47), let d = integer() else { return .nan }
            year = day; monthIndex = m - 1; day = d
        } else if monthIndex == nil && take(47) {
            monthIndex = day - 1
            guard let d = integer() else { return .nan }
            day = d; _ = take(47)
            guard next != nil else { return .nan }
        } else {
            _ = take(45)
            skipTrivia()
            _ = take(44)
            if monthIndex == nil {
                monthIndex = month(at: index)
                while let c = next, c != 45 && c != 44 && !space(c) { index += 1 }
                guard next != nil else { return .nan }
                index += 1
            }
        }
        guard let m = monthIndex, (0..<12).contains(m), (1...31).contains(day) else { return .nan }
        if next != nil && year == nil {
            let beforeYear = index
            guard let candidate = integer() else { return .nan }
            if next == 58 { index = beforeYear } else { year = candidate }
        }
        var hour = 0, minute = 0, second = 0
        if let c = next, space(c) || c == 44 {
            index += 1
            if word("at") { skipTrivia() }
            skipTrivia()
        }
        if let h = integer() {
            guard (0...23).contains(h), take(58), let minutes = integer(), (0...59).contains(minutes) else { return .nan }
            hour = h; minute = minutes
            if take(58) {
                guard let seconds = integer(), (0...59).contains(seconds) else { return .nan }
                second = seconds
            }
            skipTrivia()
            if word("am") {
                guard hour <= 12 else { return .nan }
                if hour == 12 { hour = 0 }
            } else if word("pm") {
                guard hour <= 12 else { return .nan }
                if hour != 12 { hour += 12 }
            }
            skipTrivia()
        }
        if year == nil, let c = next, digit(c) { year = integer(); skipTrivia() }
        var offset: Int? = word("gmt") || word("utc") ? 0 : nil
        if next == 43 || next == 45 {
            guard let n = integer(), abs(n) <= 9959 else { return .nan }
            let v = abs(n), sign = n < 0 ? -1 : 1
            if take(58) {
                guard let minutes = integer() else { return .nan }
                offset = sign * (v * 60 + minutes)
            } else {
                offset = sign * (v < 24 ? v * 60 : v / 100 * 60 + v % 100)
            }
        } else {
            for (name, minutes) in Self.zones where word(name) { offset = minutes; break }
        }
        skipTrivia()
        if next != nil, year == nil { year = integer(); skipTrivia() }
        guard next == nil else { return .nan }
        var y = year ?? 2000
        if (0..<100).contains(y) { y += y < 50 ? 2000 : 1900 }
        let time = JSCalendar.make([Double(y), Double(m), Double(day), Double(hour), Double(minute), Double(second), 0])
        return JSCalendar.clip(offset.map { time - Double($0) * 60_000 } ?? DateHost.utc(time))
    }
}

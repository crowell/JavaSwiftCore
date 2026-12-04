// Units are ordered from largest to smallest for both style resolution and formatting.
private let durationUnits = ["years","months","weeks","days","hours","minutes","seconds","milliseconds","microseconds","nanoseconds"]
private let nanosPerUnit: [UInt64] = [86_400_000_000_000,3_600_000_000_000,60_000_000_000,1_000_000_000,1_000_000,1_000,1]

private struct DurationRecord {
    var values: [BigInteger] = []
    let negative: Bool

    init(_ raw: [Double]) throws {
        negative = raw.contains { $0 < 0 }
        guard !negative || !raw.contains(where: { $0 > 0 }) else { throw Problem.js("RangeError") }
        let bound = try BigInteger.one.shifted(53).times(BigInteger([1_000_000_000]))
        var total = BigInteger.zero
        for (i,value) in raw.enumerated() {
            guard value.isFinite else { throw Problem.js("RangeError") }
            let n = try BigInteger.from(abs(value))
            if i < 3 {
                guard n.bitCount <= 32 else { throw Problem.js("RangeError") }
            } else {
                let scale = nanosPerUnit[i-3]
                total = try total.adding(n.times(BigInteger.from(Double(scale))))
            }
            values.append(n)
        }
        guard total < bound else { throw Problem.js("RangeError") }
    }

    // An ISO fraction is permitted only on the final time component. Split it into
    // smaller duration units before applying the same magnitude checks as a property bag.
    static func iso(_ text: Units) throws -> Self {
        let b = text.map { (97...122).contains($0) ? $0-32 : $0 }
        var i = 0, time = false, last = -1
        let negative = b.first == 45
        if negative || b.first == 43 { i += 1 }
        guard i < b.count, b[i] == 80 else { throw Problem.js("RangeError") }
        i += 1
        var values = Array(repeating:0.0,count:10)
        while i < b.count {
            if b[i] == 84 {
                guard !time else { throw Problem.js("RangeError") }
                time = true; i += 1
            }
            let start = i
            while i < b.count, (48...57).contains(b[i]) { i += 1 }
            guard i > start, let whole = Double(String(decoding:b[start..<i],as:UTF16.self)) else { throw Problem.js("RangeError") }
            var fraction: UInt64 = 0, places = 0
            if i < b.count, b[i] == 46 || b[i] == 44 {
                i += 1
                while i < b.count, (48...57).contains(b[i]) {
                    guard places < 9 else { throw Problem.js("RangeError") }
                    fraction = fraction * 10 + UInt64(b[i]-48); places += 1; i += 1
                }
                guard places > 0 else { throw Problem.js("RangeError") }
            }
            guard i < b.count else { throw Problem.js("RangeError") }
            let index: Int
            switch (time,b[i]) {
            case (false,89): index = 0
            case (false,77): index = 1
            case (false,87): index = 2
            case (false,68): index = 3
            case (true,72): index = 4
            case (true,77): index = 5
            case (true,83): index = 6
            default: throw Problem.js("RangeError")
            }
            guard index > last else { throw Problem.js("RangeError") }
            i += 1; last = index; values[index] = whole
            if places > 0 {
                guard time, i == b.count else { throw Problem.js("RangeError") }
                for _ in places..<9 { fraction *= 10 }
                var nanos = fraction * (nanosPerUnit[index-3] / 1_000_000_000)
                for j in (index+1)...9 {
                    let scale = nanosPerUnit[j-3]
                    values[j] = Double(nanos / scale); nanos %= scale
                }
            }
        }
        guard last >= 0 else { throw Problem.js("RangeError") }
        return try Self(negative ? values.map { -$0 } : values)
    }

    func combined(at index: Int) throws -> (text: String, nonzero: Bool) {
        let scale = nanosPerUnit[index-3]
        var n = BigInteger.zero
        for j in index..<values.count { n = try n.adding(values[j].times(BigInteger.from(Double(nanosPerUnit[j-3])))) }
        let (whole,remainder) = try n.divided(BigInteger.from(Double(scale)))
        let fractional = remainder.string(), width = String(scale).count-1
        return (whole.string() + "." + String(repeating:"0",count:width-fractional.count) + fractional,!n.isZero)
    }
}

extension JavaScriptRealm {
    func resolvedNumberingSystem(options: IntlOptions, requested: LocaleIdentifier, tag: inout LocaleIdentifier) throws -> String {
        let option = try options.text("numberingSystem")
        if let option { try validateUnicodeType(option, option:"numberingSystem") }
        let extensionValue = requested.keywords["nu"].flatMap { LocaleData.digits[$0] == nil ? nil : $0 }
        let chosen = option.flatMap { LocaleData.digits[$0] == nil ? nil : $0 } ?? extensionValue ?? HostText.numberingSystem(tag.base)
        if chosen == extensionValue { tag.keywords["nu"] = chosen }
        return chosen
    }

    func configureDuration(_ s: IntlService, options o: IntlOptions, requested: LocaleIdentifier, tag: inout LocaleIdentifier) throws {
        _ = try o.text("localeMatcher",choices:["best fit","lookup"])
        s.put("numberingSystem",try resolvedNumberingSystem(options:o,requested:requested,tag:&tag))
        let widths = ["long","short","narrow"]
        let base = try o.text("style",choices:widths + ["digital"],fallback:"short") ?? "short"
        s.put("style",base)
        var previousNumeric = false
        for (i,unit) in durationUnits.enumerated() {
            let choices = i < 4 ? widths : i < 7 ? widths + ["numeric","2-digit"] : widths + ["numeric"]
            let explicit = try o.text(unit,choices:choices)
            var style = explicit ?? (base == "digital" ? (i < 4 ? "short" : "numeric") : previousNumeric ? "numeric" : base)
            let numeric = style == "numeric" || style == "2-digit"
            let always = explicit != nil || base == "digital" && (4...6).contains(i)
            let display = try o.text(unit+"Display",choices:["auto","always"],fallback:always ? "always" : "auto") ?? "auto"
            if previousNumeric && !numeric { throw Problem.js("RangeError") }
            if previousNumeric && (i == 5 || i == 6) { style = "2-digit" }
            s.put(unit,style); s.put(unit+"Display",display)
            previousNumeric = numeric
        }
        let fraction = try o.get("fractionalDigits")
        if !fraction.same(.undefined) {
            s.put("fractionalDigits",try .number(Double(o.integer(fraction,from:0,to:9,fallback:0))))
        }
    }

    private func durationRecord(_ input: Value) throws -> DurationRecord {
        if case .string(let text) = input { return try DurationRecord.iso(text) }
        guard let id = objectID(input) else { throw Problem.js("TypeError") }
        if case .duration(let fields) = heap[id].temporal?.value { return try DurationRecord(fields) }
        var raw = Array(repeating:0.0,count:10), any = false
        for i in durationUnits.indices.sorted(by: { durationUnits[$0] < durationUnits[$1] }) {
            let value = try property(input,Units(durationUnits[i].utf16))
            if value.same(.undefined) { continue }
            let n = try numberValue(value)
            guard n.isFinite, n.rounded(.towardZero) == n else { throw Problem.js("RangeError") }
            any = true; raw[i] = n
        }
        guard any else { throw Problem.js("TypeError") }
        return try DurationRecord(raw)
    }

    func durationOutput(_ s: IntlService, input: Value, parts: Bool) throws -> Value {
        let duration = try durationRecord(input)
        typealias Field = (part: IntlPart, unit: String?)
        var groups: [[Field]] = [], clock = false
        let numbering = s.string("numberingSystem","latn")
        let timeSeparator = s.localePattern(LocaleData.timeSeparators,key:":" + numbering)
        let clockPattern = s.localePattern(LocaleData.clockPatterns) ?? "h:mm:ss"
        let separators = clockPattern.split(whereSeparator: { "hHms".contains($0) }).map { $0.replacingOccurrences(of:"'",with:"") }
        for (i,unit) in durationUnits.enumerated() {
            let style = s.string(unit), numeric = style == "numeric" || style == "2-digit"
            let fold = (6...8).contains(i) && s.string(durationUnits[i+1]) == "numeric"
            let amount = try fold ? duration.combined(at:i) : (duration.values[i].string(),!duration.values[i].isZero)
            let requiredMinute = i == 5 && clock && (s.string("secondsDisplay") == "always" || duration.values[6...].contains(where: { !$0.isZero }))
            if amount.1 || s.string(unit+"Display") == "always" || requiredMinute {
                let format = IntlService(.number,tag:s.tag)
                format.put("numberingSystem",s.string("numberingSystem"))
                format.put("useGrouping",numeric ? .bool(false) : .string(Units("auto".utf16)))
                format.put("minimumIntegerDigits",.number(style == "2-digit" ? 2 : 1))
                format.put("minimumFractionDigits",.number(Double(fold ? s.int("fractionalDigits",0) : 0)))
                format.put("maximumFractionDigits",.number(Double(fold ? s.int("fractionalDigits",9) : 0)))
                format.put("roundingMode","trunc")
                let singular = String(unit.dropLast())
                if !numeric { format.put("style","unit"); format.put("unit",singular); format.put("unitDisplay",style) }
                let minus = groups.isEmpty && duration.negative
                let number = IntlNumeric(approximate:minus ? -(Double(amount.0) ?? 0) : Double(amount.0) ?? 0, decimal:fold ? amount.0 : nil)
                let fields = try exactNumericParts(format,number).map { (part:$0,unit:Optional(singular)) }
                if clock && numeric {
                    let sep = timeSeparator ?? (numbering == "latn" ? (i == 6 ? separators.last : separators.first) : nil) ?? ":"
                    groups[groups.count-1].append((("literal",Units(sep.utf16)),nil))
                    groups[groups.count-1] += fields
                } else { groups.append(fields) }
                clock = numeric
            }
            if fold { break }
        }
        let strings = groups.map { Units($0.flatMap { $0.part.value }) }
        let style = s.string("style")
        let list = try listParts(strings,locale:s.tag,type:"unit",style:style == "digital" ? "short" : style)
        if !parts { return .string(Units(list.flatMap(\.value))) }
        var index = 0, output: [Value] = []
        for element in list {
            let fields: [Field]
            if element.type == "element" { fields = groups[index]; index += 1 }
            else { fields = [(element,nil)] }
            for field in fields {
                var object = HeapObject(prototype:prototypes["Object"])
                object.set(Units("type".utf16),.string(Units(field.part.type.utf16)))
                object.set(Units("value".utf16),.string(field.part.value))
                if let unit = field.unit { object.set(Units("unit".utf16),.string(Units(unit.utf16))) }
                output.append(allocate(object))
            }
        }
        return makeArray(output)
    }
}

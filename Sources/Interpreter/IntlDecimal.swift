// Decimal coefficient and decimal point position used by ECMA-402 rounding.
// Keep digits through quantization so a string or BigInt never takes a binary64 detour.
struct IntlDecimal {
    let digits: [UInt8]
    private(set) var point: Int
    let negative: Bool

    init?(_ text: String, negative: Bool) {
        let fields = text.split(whereSeparator: { $0 == "e" || $0 == "E" })
        guard let mantissa = fields.first, fields.count <= 2 else { return nil }
        let exponent: Int
        if fields.count == 2 {
            guard let parsed = Int(fields[1]), (-4096...4096).contains(parsed) else { return nil }
            exponent = parsed
        } else { exponent = 0 }
        var raw: [UInt8] = [], dot: Int?
        for c in mantissa.utf8.drop(while: { $0 == 43 || $0 == 45 }) {
            if c == 46 && dot == nil { dot = raw.count }
            else if (48...57).contains(c) { raw.append(c-48) }
            else { return nil }
        }
        guard !raw.isEmpty else { return nil }
        let first = raw.firstIndex(where: { $0 != 0 }) ?? raw.count
        self.negative = negative
        if first == raw.count { digits = [0]; point = 1 }
        else {
            point = (dot ?? raw.count) + exponent - first
            digits = Array(raw[first...])
        }
    }

    var zero: Bool { digits == [0] }

    func scaled(exponent: Int) -> Self {
        var scaled = self
        scaled.point -= exponent
        return scaled
    }

    // Quantize to an integer multiple of increment * 10^magnitude.
    private func rounded(_ magnitude: Int, increment: Int, mode: String) -> (String, String) {
        let cut = point - magnitude
        var whole = Array(digits.prefix(max(0,cut)))
        whole += Array(repeating: 0, count: max(0,cut - whole.count))
        var remainder = 0
        for i in whole.indices {
            let n = remainder * 10 + Int(whole[i])
            whole[i] = UInt8(n / increment)
            remainder = n % increment
        }
        let following = cut >= 0 && cut < digits.count ? Int(digits[cut]) : 0
        let tail = cut < 0 ? !zero : digits.dropFirst(min(cut+1,digits.count)).contains { $0 != 0 }
        let inexact = remainder != 0 || following != 0 || tail
        let comparison = 10 * (2 * remainder - increment) + following * 2
        let tieUp = mode == "halfExpand" || mode == "halfCeil" && !negative || mode == "halfFloor" && negative ||
            mode == "halfEven" && (whole.last ?? 0) % 2 != 0
        let up = mode == "expand" || mode == "ceil" && !negative || mode == "floor" && negative ||
            mode.hasPrefix("half") && (comparison > 0 || comparison == 0 && (tail || tieUp))
        var carry = inexact && up ? increment : 0
        for i in whole.indices.reversed() {
            let n = Int(whole[i]) * increment + carry
            whole[i] = UInt8(n % 10); carry = n / 10
        }
        var leading: [UInt8] = []
        while carry > 0 { leading.append(UInt8(carry % 10)); carry /= 10 }
        let coeff = (leading.reversed() + whole).drop(while: { $0 == 0 })
        var text = String(decoding: coeff.map { $0 + 48 }, as: UTF8.self)
        if text.isEmpty { return ("0", "") }
        if magnitude >= 0 { return (text + String(repeating: "0", count: magnitude), "") }
        if text.count <= -magnitude { text = String(repeating: "0", count: 1 - magnitude - text.count) + text }
        return (String(text.dropLast(-magnitude)), String(text.suffix(-magnitude)))
    }

    func formatted(_ s: IntlService) -> (integer: String, fraction: String) {
        let maxFraction = s.int("maximumFractionDigits",3), maxSignificant = s.int("maximumSignificantDigits",0)
        let significantMagnitude = point - maxSignificant, fractionMagnitude = -maxFraction
        let priority = s.string("roundingPriority", "auto")
        let significant = maxSignificant > 0 && (priority == "auto" ||
            (priority == "morePrecision" ? significantMagnitude <= fractionMagnitude : significantMagnitude > fractionMagnitude))
        let magnitude = significant ? significantMagnitude : fractionMagnitude
        var (integer, fraction) = rounded(magnitude, increment: s.int("roundingIncrement",1), mode: s.string("roundingMode","halfExpand"))
        while fraction.last == "0" { fraction.removeLast() }
        var minimum = s.int("minimumFractionDigits",0)
        if significant {
            let significantDigits = (integer + fraction).drop(while: { $0 == "0" }).count
            let present = max(1, significantDigits)
            minimum = fraction.count + max(0,s.int("minimumSignificantDigits",1)-present)
        }
        if !(fraction.isEmpty && s.string("trailingZeroDisplay") == "stripIfInteger") {
            fraction += String(repeating: "0", count: max(0,minimum-fraction.count))
        }
        integer = String(repeating:"0",count:max(0,s.int("minimumIntegerDigits",1)-integer.count)) + integer
        return (integer,fraction)
    }
}

extension IntlService {
    func compactExponent(magnitude: Int, width: String) -> Int {
        guard magnitude >= 3 else { return 0 }
        for power in stride(from:min(20,magnitude),through:3,by:-1) {
            if let pattern = localePattern(LocaleData.compactPatterns,key:":" + width + ":" + String(power) + ":other") {
                let zeros = pattern.filter { $0 == "0" }.count
                return pattern == "0" || zeros == 0 ? 0 : power + 1 - zeros
            }
        }
        return 0
    }

    func localePattern(_ table: [String:String], key: String = "") -> String? {
        var locale = tag.base
        var seen: Set<String> = []
        while seen.insert(locale).inserted {
            if let value = table[locale + key] { return value }
            if locale == "root" { break }
            if let parent = LocaleData.parents[locale] { locale = parent }
            else if locale == tag.base, tag.script == nil, tag.region != nil, let script = tag.maximized().script,
                    script != (try? LocaleIdentifier(tag.language))?.maximized().script {
                locale = tag.language + "-" + script
            }
            else if let dash = locale.lastIndex(of:"-") { locale = String(locale[..<dash]) }
            else { locale = "root" }
        }
        return nil
    }
}

extension JavaScriptRealm {
    private func unitPattern(_ s: IntlService, name: String, width: String, category: String) -> String? {
        for style in width == "short" ? [width] : [width,"short"] {
            for form in category == "other" ? [category] : [category,"other"] {
                if let pattern = s.localePattern(LocaleData.unitPatterns, key: ":" + style + ":" + name + ":" + form) { return pattern }
            }
        }
        return nil
    }

    func numberAffix(_ text: Substring, type: String = "unit") -> [IntlPart] {
        guard let first = text.firstIndex(where: { !$0.isWhitespace }),
              let last = text.lastIndex(where: { !$0.isWhitespace }) else {
            return text.isEmpty ? [] : [("literal",Units(text.utf16))]
        }
        var parts: [IntlPart] = []
        if first != text.startIndex { parts.append(("literal",Units(text[..<first].utf16))) }
        parts.append((type,Units(text[first...last].utf16)))
        if last != text.index(before:text.endIndex) { parts.append(("literal",Units(text[text.index(after:last)...].utf16))) }
        return parts
    }

    func measurementParts(_ s: IntlService, number: [IntlPart], decimal: String, name: String, width: String, exponent: Int = 0) -> [IntlPart]? {
        let category = decimal.isEmpty ? "other" : pluralCategory(s,decimal:decimal,exponent:exponent)
        let pattern: String
        if let sample = Double(decimal), sample.isFinite,
           let platform = HostNumber.speedPattern(unit:name,sample:abs(sample),width:width,locale:s.tag.base) { pattern = platform }
        else if let direct = unitPattern(s,name:name,width:width,category:category) { pattern = direct }
        else {
            let compound = name.components(separatedBy:"-per-")
            guard compound.count == 2, let numerator = unitPattern(s,name:compound[0],width:width,category:category) else { return nil }
            if let per = s.localePattern(LocaleData.unitPatterns,key:":"+width+":"+compound[1]+":per") {
                pattern = per.replacingOccurrences(of:"{0}",with:numerator)
            } else {
                guard let denominator = unitPattern(s,name:compound[1],width:width,category:"one") else { return nil }
                let label = denominator.replacingOccurrences(of:"{0}",with:"").trimmingCharacters(in:.whitespaces)
                let per = s.localePattern(LocaleData.unitPatterns,key:":"+width+":per") ?? "{0}/{1}"
                pattern = HostText.combine(per,numerator,label)
            }
        }
        guard let placeholder = pattern.range(of:"{0}") else { return numberAffix(pattern[...]) }
        return numberAffix(pattern[..<placeholder.lowerBound]) + number + numberAffix(pattern[placeholder.upperBound...])
    }

    private func notationParts(_ s: IntlService, value: IntlDecimal, notation: String) -> [IntlPart]? {
        let requested = s.string("compactDisplay","short")
        // CLDR's root long decimalFormatLength aliases the requested locale's short format.
        let width = requested == "long" && s.localePattern(LocaleData.compactPatterns,key:":long:3:other") == nil ? "short" : requested
        func compactPattern(_ power: Int, _ category: String) -> String? {
            guard power >= 3 else { return nil }
            // Above the greatest defined magnitude the locale reuses its final pattern.
            for n in stride(from:min(20,power),through:3,by:-1) {
                let key = ":" + width + ":" + String(n) + ":"
                if let pattern = s.localePattern(LocaleData.compactPatterns,key:key + category)
                    ?? s.localePattern(LocaleData.compactPatterns,key:key + "other") { return pattern }
            }
            return nil
        }
        func exponent(_ magnitude: Int) -> Int {
            switch notation {
            case "scientific": return magnitude
            case "engineering": return magnitude - (magnitude % 3 + 3) % 3
            default:
                return s.compactExponent(magnitude:magnitude,width:width)
            }
        }
        var magnitude = value.zero ? 0 : value.point - 1
        var scale = exponent(magnitude)
        var digits = value.scaled(exponent:scale).formatted(s)
        let renderedMagnitude = digits.integer.drop(while:{ $0 == "0" }).count - 1
        if renderedMagnitude >= 0 && renderedMagnitude + scale > magnitude {
            magnitude = renderedMagnitude + scale
            let next = exponent(magnitude)
            if next != scale {
                scale = next
                digits = value.scaled(exponent:scale).formatted(s)
            }
        }
        let host = hostNumeric(s)
        let number = host.localizedDecimal(digits.integer,digits.fraction,negative:value.negative,service:s)
        let decimal = digits.integer + (digits.fraction.isEmpty ? "" : "." + digits.fraction)
        let parts: [IntlPart]
        if notation != "compact" {
            parts = number + host.exponentParts(scale,service:s)
        } else if scale != 0, let pattern = compactPattern(magnitude,pluralCategory(s,decimal:decimal)) {
            let literal = pattern.replacingOccurrences(of:"'",with:"")
            if let first = literal.firstIndex(of:"0"), let last = literal.lastIndex(of:"0") {
                parts = numberAffix(literal[..<first],type:"compact") + number + numberAffix(literal[literal.index(after:last)...],type:"compact")
            } else {
                parts = numberAffix(literal[...],type:"compact")
            }
        } else {
            parts = number
        }
        if s.string("style") == "unit" {
            return measurementParts(s,number:parts,decimal:decimal,name:s.string("unit"),width:s.string("unitDisplay"),exponent:scale)
        }
        return parts
    }

    private func currencyOrPercentParts(_ s: IntlService, value: IntlNumeric, decimal: IntlDecimal?) throws -> [IntlPart] {
        let percent = s.string("style") == "percent"
        let named = !percent && s.string("currencyDisplay") == "name"
        let notation = s.string("notation","standard")
        // Use a decimal formatter for the digit groups and a currency/percent formatter
        // for the locale's sign, symbol, currency name and placement around the amount.
        if s.numberAndAffixFormats == nil {
            let number = IntlService(.number,tag:s.tag), affix = IntlService(.number,tag:s.tag)
            number.options = s.options
            number.put("style","decimal")
            if notation == "compact" && !named && !percent { number.put("compactDisplay","short") }
            affix.options = s.options
            affix.put("notation","standard")
            if notation == "compact" && !named { affix.put("currencySign","standard") }
            s.numberAndAffixFormats = (number,affix)
        }
        guard let formats = s.numberAndAffixFormats else { throw InterpreterFault.invalidProgram }
        let host = hostNumeric(formats.affix), numberHost = hostNumeric(formats.number)
        let amount = decimal?.scaled(exponent:percent ? -2 : 0)
        let digits = amount?.formatted(s)
        let zero = digits.map { ($0.integer + $0.fraction).allSatisfy { $0 == "0" } } ?? false
        let sign = s.string("signDisplay","auto")
        let negative = value.approximate.sign == .minus && !value.approximate.isNaN && sign != "never"
            && !(zero && (sign == "negative" || sign == "exceptZero"))
        let sample = named && value.approximate.isFinite ? value : IntlNumeric(approximate:negative ? -1 : 1,decimal:nil)
        let template = try host.format(sample,formats.affix)
        let numericTypes = ["integer","group","decimal","fraction"]
        guard let first = template.firstIndex(where:{ numericTypes.contains($0.type) }),
              let last = template.lastIndex(where:{ numericTypes.contains($0.type) }) else { return try host.format(value,formats.affix) }
        let number: [IntlPart]
        if notation != "standard", let amount, let parts = notationParts(formats.number,value:amount,notation:notation) {
            number = parts.filter { $0.type != "plusSign" && $0.type != "minusSign" }
        } else if let digits {
            number = numberHost.localizedDecimal(digits.integer,digits.fraction,negative:false,service:formats.number,includeSign:false)
        } else if value.approximate.isNaN { number = [("nan",host.nanSymbol)] }
        else { number = [("infinity",Units("∞".utf16))] }
        let signed: [IntlPart]
        if named {
            let signParts = numberHost.signParts(negative:value.approximate.sign == .minus && !value.approximate.isNaN,
                                                 display:sign,zero:zero || value.approximate.isNaN)
            // Named currencies follow the locale's decimal-number sign pattern.
            signed = signParts + number
        } else {
            signed = template[..<first].filter { $0.type == "minusSign" || $0.type == "plusSign" } + number
        }
        let rounded = digits.map { $0.integer + ($0.fraction.isEmpty ? "" : "." + $0.fraction) } ?? ""
        if percent && notation == "compact",
           let result = measurementParts(s,number:signed,decimal:rounded,name:"percent",width:"short") { return result }
        if named, let label = template.first(where:{ $0.type == "currency" }) {
            let category = rounded.isEmpty ? "other" : pluralCategory(s,decimal:rounded)
            let pattern = s.localePattern(LocaleData.unitPatterns,key:":currency:" + category)
                ?? s.localePattern(LocaleData.unitPatterns,key:":currency:other")
            if let pattern, let n = pattern.range(of:"{0}"), let c = pattern.range(of:"{1}") {
                let head = n.lowerBound < c.lowerBound ? n : c
                let tail = n.lowerBound < c.lowerBound ? c : n
                let first = n.lowerBound < c.lowerBound ? signed : [label]
                let last = n.lowerBound < c.lowerBound ? [label] : signed
                func literal(_ slice: Substring) -> [IntlPart] { slice.isEmpty ? [] : [("literal",Units(slice.utf16))] }
                return literal(pattern[..<head.lowerBound]) + first + literal(pattern[head.upperBound..<tail.lowerBound]) + last + literal(pattern[tail.upperBound...])
            }
        }
        let result = Array(template[..<first]) + number + template[(last+1)...]
        return sign == "exceptZero" && (zero || value.approximate.isNaN) ? result.filter { $0.type != "plusSign" } : result
    }

    func exactNumericParts(_ s: IntlService, _ value: IntlNumeric) throws -> [IntlPart] {
        let host = hostNumeric(s)
        let style = s.string("style","decimal")
        let notation = s.string("notation","standard")
        if style == "percent" || style == "currency" {
            return try currencyOrPercentParts(s,value:value,decimal:IntlDecimal(value.decimal ?? numberText(value.approximate),negative:value.approximate.sign == .minus))
        }
        if style == "unit" && !value.approximate.isFinite && value.decimal == nil {
            let number = try host.format(value,s,includeUnit:false)
            if let parts = measurementParts(s,number:number,decimal:"",name:s.string("unit"),width:s.string("unitDisplay")) { return parts }
        }
        if ["decimal","unit"].contains(style), ["scientific","engineering","compact"].contains(notation),
           let x = IntlDecimal(value.decimal ?? numberText(value.approximate),negative:value.approximate.sign == .minus),
           let parts = notationParts(s,value:x,notation:notation) {
            return parts
        }
        if ["decimal","unit"].contains(style), s.string("notation","standard") == "standard",
           let x = IntlDecimal(value.decimal ?? numberText(value.approximate), negative:value.approximate.sign == .minus) {
            let digits = x.formatted(s)
            let parts = host.localizedDecimal(digits.integer, digits.fraction, negative:x.negative, service:s)
            if style == "decimal" { return parts }
            let decimal = digits.integer + (digits.fraction.isEmpty ? "" : "." + digits.fraction)
            if let result = measurementParts(s,number:parts,decimal:decimal,name:s.string("unit"),width:s.string("unitDisplay")) { return result }
        }
        return try host.format(value,s)
    }
}

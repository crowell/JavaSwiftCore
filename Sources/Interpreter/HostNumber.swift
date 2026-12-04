import Foundation

final class HostNumber {
    private let formatter: NumberFormatter
    private let plural: Bool
    static func currencyDigits(_ code: String) -> Int {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.numberStyle = .currency; formatter.currencyCode = code
        let example = formatter.string(from: 1) ?? ""
        guard let separator = formatter.currencyDecimalSeparator, !separator.isEmpty,
              let fraction = example.components(separatedBy:separator).dropFirst().first else { return 0 }
        return fraction.prefix(while: { $0.isNumber }).count
    }

    init(_ s: IntlService) {
        formatter = NumberFormatter()
        plural = s.kind == .plural
        var locale = s.tag.base.replacingOccurrences(of: "-", with: "_") + "@numbers=" + s.string("numberingSystem","latn")
        if s.string("style") == "currency" && s.string("currencyDisplay") == "name" {
            locale += ";currency=" + s.string("currency")
        }
        formatter.locale = Locale(identifier:plural ? "en_US_POSIX" : locale)
        let style = s.string("style")
        if s.string("notation") == "scientific" || s.string("notation") == "engineering" { formatter.numberStyle = .scientific }
        else if style == "percent" { formatter.numberStyle = .percent }
        else if style == "currency" {
            switch s.string("currencyDisplay") {
            case "code": formatter.numberStyle = .currencyISOCode
            case "name": formatter.numberStyle = .currencyPlural
            default: formatter.numberStyle = s.string("currencySign") == "accounting" ? .currencyAccounting : .currency
            }
            formatter.currencyCode = s.string("currency")
            let display = s.string("currencyDisplay")
            if display == "never" { formatter.currencySymbol = "" }
            if display == "formalSymbol" || display == "narrowSymbol" {
                let key = ":currency:" + s.string("currency") + (display == "formalSymbol" ? ":formal" : ":narrow")
                if let symbol = s.localePattern(LocaleData.displayNames, key: key) { formatter.currencySymbol = symbol }
            }
        } else { formatter.numberStyle = .decimal }
        formatter.minimumIntegerDigits = s.int("minimumIntegerDigits",1); formatter.maximumIntegerDigits = 1000
        formatter.minimumFractionDigits = s.int("minimumFractionDigits",0); formatter.maximumFractionDigits = s.int("maximumFractionDigits",3)
        if !s.get("maximumSignificantDigits").same(.undefined) {
            formatter.usesSignificantDigits = true
            formatter.minimumSignificantDigits = s.int("minimumSignificantDigits",1); formatter.maximumSignificantDigits = s.int("maximumSignificantDigits",21)
        }
        formatter.usesGroupingSeparator = !plural && s.get("useGrouping").truthy
        let inc = s.int("roundingIncrement",1)
        if inc != 1 { formatter.roundingIncrement = NSNumber(value: Double(inc)*pow(10,-Double(formatter.maximumFractionDigits))) }
        switch s.string("roundingMode") {
        case "ceil": formatter.roundingMode = .ceiling
        case "floor": formatter.roundingMode = .floor
        case "trunc": formatter.roundingMode = .down
        case "expand": formatter.roundingMode = .up
        case "halfTrunc": formatter.roundingMode = .halfDown
        case "halfEven": formatter.roundingMode = .halfEven
        default: formatter.roundingMode = .halfUp
        }
    }
    func pluralDigits(_ x: Double, _ s: IntlService) throws -> String {
        guard let text = formatter.string(from:NSNumber(value:abs(x))) else { throw Problem.js("RangeError") }
        if s.string("trailingZeroDisplay") == "stripIfInteger", let dot = text.firstIndex(of:"."), text[text.index(after:dot)...].allSatisfy({ $0 == "0" }) { return String(text[..<dot]) }
        return text
    }

    func format(_ value: IntlNumeric, _ s: IntlService, includeUnit: Bool = true) throws -> [IntlPart] {
        let n = value.approximate
        let sign = s.string("signDisplay","auto")
        let suppress = sign == "never" || (sign == "exceptZero" || sign == "negative") && n == 0
        let number: NSNumber
        if let decimal = value.decimal, n != 0 {
            let exact = NSDecimalNumber(string: decimal, locale: Locale(identifier:"en_US_POSIX"))
            number = exact == .notANumber ? NSNumber(value:suppress ? abs(n) : n) : suppress && n < 0 ? exact.multiplying(by: -1) : exact
        } else { number = NSNumber(value:suppress ? abs(n) : n) }
        var text: String
        if n.isNaN { text = formatter.notANumberSymbol ?? "NaN" }
        else if n.isInfinite && value.decimal == nil {
            text = ((n < 0 && !suppress) ? formatter.minusSign ?? "-" : "") + "∞"
        } else {
            guard let result = formatter.string(from:number) else { throw Problem.js("RangeError") }; text = result
        }
        if sign == "always" && (n.sign == .plus || n.isNaN) || sign == "exceptZero" && n > 0 { text = (formatter.plusSign ?? "+") + text }
        let decimal = formatter.numberStyle == .currency ? formatter.currencyDecimalSeparator : formatter.decimalSeparator
        let grouping = formatter.numberStyle == .currency ? formatter.currencyGroupingSeparator : formatter.groupingSeparator
        var tokens: [(String,String)] = []
        if #available(macOS 12, *), formatter.numberStyle == .currencyPlural {
            let minimum = formatter.minimumFractionDigits
            let maximum = max(minimum,formatter.maximumFractionDigits)
            let style = Decimal.FormatStyle.Currency(code:s.string("currency"),locale:formatter.locale)
                .presentation(.fullName)
                .precision(.fractionLength(minimum...maximum))
            let sample = number.doubleValue.isFinite ? number.decimalValue : Decimal(0)
            let localized = sample.formatted(style.attributed)
            for run in localized.runs where run.numberSymbol == .currency {
                let label = String(localized[run.range].characters)
                if !label.isEmpty { tokens.append((label,"currency")) }
            }
        }
        for (symbol, kind) in [(formatter.minusSign,"minusSign"),(formatter.plusSign,"plusSign"),(decimal,"decimal"),(grouping,"group"),(formatter.percentSymbol,"percentSign"),(formatter.exponentSymbol,"exponentSeparator"),(formatter.currencySymbol,"currency"),(formatter.currencyCode,"currency"),(formatter.notANumberSymbol,"nan"),("∞","infinity")] {
            if let symbol {
                // ICU reports directional controls surrounding a sign as literal parts.
                let token = ["minusSign","plusSign","percentSign"].contains(kind)
                    ? String(symbol.unicodeScalars.filter { ![0x061c,0x200e,0x200f].contains($0.value) }) : symbol
                if !token.isEmpty { tokens.append((token,kind)) }
            }
        }
        tokens.sort { $0.0.count > $1.0.count }
        var parts: [IntlPart] = [], numeric = "integer", i = text.startIndex
        while i < text.endIndex {
            let start = i
            let type: String
            if text[i].isNumber {
                type = numeric
                repeat { i = text.index(after:i) } while i < text.endIndex && text[i].isNumber
            } else if let (symbol,kind) = tokens.first(where: { text[i...].hasPrefix($0.0) }) {
                i = text.index(i,offsetBy:symbol.count)
                type = kind == "minusSign" && numeric == "exponentInteger" ? "exponentMinusSign" : kind
                if kind == "decimal" { numeric = "fraction" }
                if kind == "exponentSeparator" { numeric = "exponentInteger" }
            } else { i = text.index(after:i); type = "literal" }
            let piece = Units(text[start..<i].utf16)
            if type == "literal" && parts.last?.type == type { parts[parts.count-1].value += piece } else { parts.append((type,piece)) }
        }
        if s.string("trailingZeroDisplay") == "stripIfInteger", let f = parts.first(where: { $0.type == "fraction" }), String(decoding:f.value,as:UTF16.self).allSatisfy({ $0.wholeNumberValue == 0 }) {
            parts.removeAll { $0.type == "decimal" || $0.type == "fraction" }
        }
        for i in parts.indices where parts[i].type == "group" {
            if i == 0 || i+1 == parts.count || parts[i-1].type != "integer" || parts[i+1].type != "integer" { parts[i].type = "literal" }
        }
        if includeUnit, s.string("style") == "unit" {
            let unit = s.string("unit"), width = s.string("unitDisplay")
            guard let label = HostNumber.unitName(unit, number:n, style:width, locale:s.tag.base) else { throw Problem.unsupported("localized measurement unit " + unit) }
            if width != "narrow" { parts.append(("literal",[32])) }; parts.append(("unit",Units(label.utf16)))
        }
        return parts
    }

    static func speedPattern(unit: String, sample: Double, width: String, locale: String) -> String? {
        let speed: UnitSpeed
        switch unit {
        case "kilometer-per-hour": speed = .kilometersPerHour
        case "mile-per-hour": speed = .milesPerHour
        case "meter-per-second": speed = .metersPerSecond
        default: return nil
        }
        let formatter = MeasurementFormatter()
        formatter.locale = Locale(identifier:locale)
        formatter.unitOptions = .providedUnit
        formatter.unitStyle = width == "long" ? .long : width == "narrow" ? .short : .medium
        let measurement = formatter.string(from: Measurement(value:sample,unit:speed))
        guard let numeric = formatter.numberFormatter.string(from:NSNumber(value:sample)),
              let position = measurement.range(of:numeric) else { return nil }
        return measurement.replacingCharacters(in:position,with:"{0}")
    }

    private static func unitName(_ unit: String, number: Double, style: String, locale: String) -> String? {
        let units: [String: Unit] = ["hour":UnitDuration.hours,"minute":UnitDuration.minutes,"second":UnitDuration.seconds,"millisecond":UnitDuration.milliseconds,"microsecond":UnitDuration.microseconds,"nanosecond":UnitDuration.nanoseconds,
            "meter":UnitLength.meters,"kilometer":UnitLength.kilometers,"centimeter":UnitLength.centimeters,"millimeter":UnitLength.millimeters,"mile":UnitLength.miles,"inch":UnitLength.inches,"foot":UnitLength.feet,"yard":UnitLength.yards,"kilogram":UnitMass.kilograms,"gram":UnitMass.grams,"pound":UnitMass.pounds,"ounce":UnitMass.ounces,"liter":UnitVolume.liters,"milliliter":UnitVolume.milliliters,"gallon":UnitVolume.gallons,"degree":UnitAngle.degrees,"celsius":UnitTemperature.celsius,"fahrenheit":UnitTemperature.fahrenheit]
        guard let unit = units[unit] else { return nil }
        let f = MeasurementFormatter(); f.locale = Locale(identifier:locale); f.unitOptions = .providedUnit
        f.unitStyle = style == "long" ? .long : style == "narrow" ? .short : .medium
        let nf = NumberFormatter(); nf.positiveFormat = "'#'0"; nf.negativeFormat = "'#'0"; f.numberFormatter = nf
        let full = f.string(from: Measurement(value:number,unit:unit))
        let suffix = full.drop(while: { $0 == "#" || $0.isNumber || $0.isWhitespace || $0 == "." || $0 == "," })
        return suffix.isEmpty ? f.string(from:unit) : String(suffix)
    }
}

extension HostNumber {
    var nanSymbol: Units { Units((formatter.notANumberSymbol ?? "NaN").utf16) }

    func exponentParts(_ exponent: Int, service: IntlService) -> [IntlPart] {
        let alphabet = Array((LocaleData.digits[service.string("numberingSystem","latn")] ?? "0123456789").unicodeScalars)
        let ascii = String(abs(exponent))
        var digits = ""
        for byte in ascii.utf8 {
            if alphabet.count == 10 { digits.unicodeScalars.append(alphabet[Int(byte - 48)]) }
            else { digits.append(Character(UnicodeScalar(byte))) }
        }
        var parts: [IntlPart] = [("exponentSeparator",Units((formatter.exponentSymbol ?? "E").utf16))]
        if exponent < 0 { parts.append(("exponentMinusSign",Units((formatter.minusSign ?? "-").utf16))) }
        parts.append(("exponentInteger",Units(digits.utf16)))
        return parts
    }

    func signParts(negative: Bool, display: String, zero: Bool) -> [IntlPart] {
        let kind: String, sign: String
        if negative && display != "never" && !(zero && (display == "exceptZero" || display == "negative")) {
            kind = "minusSign"; sign = formatter.minusSign ?? "-"
        } else if !negative && (display == "always" || display == "exceptZero" && !zero) {
            kind = "plusSign"; sign = formatter.plusSign ?? "+"
        } else { return [] }
        var parts: [IntlPart] = []
        for scalar in sign.unicodeScalars {
            let type = [0x061c,0x200e,0x200f].contains(scalar.value) ? "literal" : kind
            if parts.last?.type == type { parts[parts.count-1].value += Units(String(scalar).utf16) }
            else { parts.append((type,Units(String(scalar).utf16))) }
        }
        return parts
    }

    func localizedDecimal(_ integer: String, _ fraction: String, negative: Bool, service: IntlService, includeSign: Bool = true) -> [IntlPart] {
        let alphabet = Array((LocaleData.digits[service.string("numberingSystem","latn")] ?? "0123456789").unicodeScalars)
        func local(_ digits: Substring) -> Units {
            guard alphabet.count == 10 else { return Units(digits.utf16) }
            var text = ""
            for d in digits.utf8 { text.unicodeScalars.append(alphabet[Int(d-48)]) }
            return Units(text.utf16)
        }
        let zero = (integer + fraction).utf8.allSatisfy { $0 == 48 }
        var parts: [IntlPart] = includeSign ? signParts(negative:negative,display:service.string("signDisplay","auto"),zero:zero) : []
        let grouping = service.string("useGrouping","auto")
        let primary = max(1, formatter.groupingSize), secondary = formatter.secondaryGroupingSize > 0 ? formatter.secondaryGroupingSize : primary
        // Locale defaults can omit separators in four-digit integers (e.g. Spanish).
        let minimum = grouping == "min2" ? 2 : grouping == "auto" && !(formatter.string(from:1000) ?? "").contains(formatter.groupingSeparator ?? ",") ? 2 : 1
        if service.get("useGrouping").truthy && integer.count >= primary + minimum {
            var groups: [Substring] = [], rest = integer[...], width = primary
            while rest.count > width {
                groups.append(rest.suffix(width)); rest = rest.dropLast(width); width = secondary
            }
            groups.append(rest)
            for (i,g) in groups.reversed().enumerated() {
                if i > 0 { parts.append(("group",Units((formatter.groupingSeparator ?? ",").utf16))) }
                parts.append(("integer",local(g)))
            }
        } else { parts.append(("integer",local(integer[...]))) }
        if !fraction.isEmpty {
            parts.append(("decimal",Units((formatter.decimalSeparator ?? ".").utf16)))
            parts.append(("fraction",local(fraction[...])))
        }
        return parts
    }
}

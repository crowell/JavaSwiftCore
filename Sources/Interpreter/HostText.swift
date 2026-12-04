import Foundation

enum HostText {
    static func localeBaseIdentifier(_ identifier: String) -> String? {
        if #available(macOS 13, *) { return Locale(identifier:identifier).identifier(.bcp47) }
        return nil
    }
    static func convert(_ s: String, method: String, form: String, locale: String?) -> String {
        if method == "normalize" {
            switch form {
            case "NFD": return s.decomposedStringWithCanonicalMapping
            case "NFKD": return s.decomposedStringWithCompatibilityMapping
            case "NFKC": return s.precomposedStringWithCompatibilityMapping
            default: return s.precomposedStringWithCanonicalMapping
            }
        }
        let requested = locale ?? (method.hasPrefix("toLocale") ? defaultLocale : "root")
        let language = requested.split(separator:"-").first?.lowercased() ?? "root"
        let loc = Locale(identifier: ["az","tr","lt","el","hy"].contains(language) ? language : "root")
        func convertRun(_ input: String) -> String {
            method.contains("Upper") ? input.uppercased(with:loc) : input.lowercased(with:loc)
        }
        if s.utf8.contains(0) {
            return s.components(separatedBy:"\0").map(convertRun).joined(separator:"\0")
        }
        return convertRun(s)
    }
}

extension HostText {
    static var defaultLocale: String {
        if #available(macOS 13, *) { return Locale.current.identifier(.bcp47) }
        return Locale.current.identifier.replacingOccurrences(of: "_", with: "-")
    }
    static func hourCycle(_ identifier: String) -> String {
        let format = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: Locale(identifier: identifier)) ?? "H"
        // The hour symbol precedes any quoted locale-specific wording ("Uhr", for example).
        var quoted = false
        for ch in format {
            if ch == "'" { quoted.toggle(); continue }
            guard !quoted else { continue }
            switch ch {
            case "K": return "h11"
            case "h": return "h12"
            case "k": return "h24"
            case "H": return "h23"
            default: continue
            }
        }
        return "h23"
    }
    static func numberingSystem(_ identifier: String) -> String {
        if #available(macOS 13, *) { return Locale(identifier: identifier).numberingSystem.identifier }
        return "latn"
    }
    static func rightToLeft(_ identifier: String) -> Bool {
        if #available(macOS 13, *) { return Locale(identifier: identifier).language.characterDirection == .rightToLeft }
        return Locale.characterDirection(forLanguage: identifier) == .rightToLeft
    }
    static let currencies: [String] = {
        let locale = Locale(identifier:"en")
        return NSLocale.isoCurrencyCodes.filter { locale.localizedString(forCurrencyCode:$0) != nil }.sorted()
    }()
    static let languages = Set(Locale.availableIdentifiers.map { $0.prefix(while: { $0 != "_" && $0 != "-" }).lowercased() })
}

extension HostText {
    static func collate(_ a: Units, _ b: Units, _ service: IntlService) -> Int {
        let coll = service.string("usage") == "search" ? "search" : service.string("collation")
        let identifier = coll == "default" ? service.tag.base : service.tag.base + "-u-co-" + coll
        func collationText(_ units: Units) -> String {
            let text = String(decoding:units,as:UTF16.self)
            func ignored(_ scalar: Unicode.Scalar) -> Bool {
                scalar.properties.generalCategory == .control && !scalar.properties.isWhitespace
            }
            guard text.unicodeScalars.contains(where:ignored) else { return text }
            return String(text.unicodeScalars.filter { !ignored($0) })
        }
        var left = collationText(a), right = collationText(b)
        var options: String.CompareOptions = []
        switch service.string("sensitivity") {
        case "base": options.formUnion([.caseInsensitive,.diacriticInsensitive])
        case "case": options.insert(.diacriticInsensitive)
        case "accent": options.insert(.caseInsensitive)
        default:
            left = left.precomposedStringWithCanonicalMapping
            right = right.precomposedStringWithCanonicalMapping
            options.insert(.literal)
        }
        if service.get("numeric").truthy { options.insert(.numeric) }
        if service.get("ignorePunctuation").truthy {
            left = left.components(separatedBy: .punctuationCharacters.union(.whitespaces)).joined()
            right = right.components(separatedBy: .punctuationCharacters.union(.whitespaces)).joined()
        }
        let locale = Locale(identifier: identifier), order = left.compare(right, options: options, locale: locale).rawValue
        if order != 0 && service.string("caseFirst") == "upper" && !options.contains(.caseInsensitive),
           left.compare(right, options: options.union(.caseInsensitive), locale: locale) == .orderedSame {
            for (l,r) in zip(left,right) where l.isUppercase != r.isUppercase { return l.isUppercase ? -1 : 1 }
        }
        return order
    }
}

extension HostText {
    // ICU's Unicode word boundaries include dictionary breaks for scripts
    // whose words are written without intervening spaces.
    private static let wordBoundary = try? NSRegularExpression(pattern:"\\b",options:.useUnicodeWordBoundaries)

    private static let wordLike = try? NSRegularExpression(
        pattern:#"[\p{wb=ALetter}\p{wb=Hebrew_Letter}\p{wb=Numeric}\p{wb=Katakana}\p{Ideographic}\p{sc=Hiragana}\p{lb=Complex_Context}]|\p{wb=ExtendNumLet}[\p{wb=Extend}\p{wb=Format}\p{wb=ZWJ}]*\p{wb=ExtendNumLet}"#
    )

    static func boundaries(_ units: Units, granularity: String) -> [(Int, Bool)] {
        let text = String(decoding: units, as: UTF16.self)
        var result: [(Int, Bool)] = []
        if granularity == "grapheme" {
            var end = 0
            for ch in text {
                end += ch.utf16.count
                result.append((end,false))
            }
            return result
        }
        if granularity == "word", let wordBoundary, let wordLike {
            let range = NSRange(location:0,length:units.count)
            var start = 0
            for match in wordBoundary.matches(in:text,range:range) where match.range.location > start {
                let end = match.range.location
                let word = wordLike.firstMatch(in:text,range:NSRange(location:start,length:end-start)) != nil
                result.append((end,word))
                start = end
            }
            return result
        }
        let sentence = granularity == "sentence"
        var cursor = 0
        func gap(to end: Int) {
            guard cursor < end else { return }
            let between = String(decoding: units[cursor..<end], as: UTF16.self)
            for character in between {
                cursor += character.utf16.count
                if character.isWhitespace && !character.isNewline && cursor < end && units[cursor] == 32 { continue }
                result.append((cursor,false))
            }
        }
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex,
                                   options: [sentence ? .bySentences : .byWords, .substringNotRequired]) { _, range, enclosing, _ in
            if sentence {
                cursor = enclosing.upperBound.utf16Offset(in: text)
                if cursor > (result.last?.0 ?? 0) { result.append((cursor,false)) }
            } else {
                gap(to: range.lowerBound.utf16Offset(in: text))
                cursor = range.upperBound.utf16Offset(in: text)
                result.append((cursor,true))
            }
        }
        if cursor < units.count && sentence { result.append((units.count,false)) }
        else { gap(to: units.count) }
        return result
    }
}

extension HostText {
    static func localizedCode(_ code: String, type: String, locale: String) -> String? {
        let loc = Locale(identifier: locale)
        let name: String?
        switch type {
        case "language":
            // The CLDR dialect table handles compound language identifiers.
            guard !code.contains("-") else { return nil }
            name = loc.localizedString(forLanguageCode: code)
        case "locale": name = loc.localizedString(forIdentifier:code)
        case "script": name = loc.localizedString(forScriptCode: code)
        case "region": name = loc.localizedString(forRegionCode: code)
        case "calendar":
            let identifier = Locale(identifier:"und@calendar=" + code).calendar.identifier
            guard String(describing:identifier) == code || identifier == .gregorian && code == "gregory" else { return nil }
            name = loc.localizedString(for:identifier)
        case "currency": name = loc.localizedString(forCurrencyCode: code)
        default: return nil
        }
        return name == code ? nil : name
    }

    static func combine(_ pattern: String, _ first: String, _ second: String) -> String {
        pattern.replacingOccurrences(of: "{0}", with: first).replacingOccurrences(of: "{1}", with: second)
    }
}

extension HostText {
    // ICU publishes its own version in the icuver resource inside the system
    // data package. The shell reads this lazily when WebKit requests it.
    static let icuVersion: (major: Int, minor: Int)? = {
        let folder = URL(fileURLWithPath:"/usr/share/icu",isDirectory:true)
        guard let files = try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil) else { return nil }
        for file in files where file.pathExtension == "dat" {
            let name = file.deletingPathExtension().lastPathComponent
            guard name.hasPrefix("icudt"), let endian = name.last, endian == "l" || endian == "b",
                  let major = Int(name.dropFirst(5).dropLast()),
                  let data = try? Data(contentsOf:file,options:.mappedIfSafe) else { continue }
            func word(_ offset: Int, _ size: Int) -> Int? {
                guard offset >= 0, offset <= data.count-size else { return nil }
                var result = 0
                for i in 0..<size { result |= Int(data[offset+i]) << (8*(endian == "l" ? i : size-i-1)) }
                return result
            }
            func matches(_ offset: Int,_ bytes: [UInt8]) -> Bool {
                offset >= 0 && offset <= data.count-bytes.count && data[offset..<offset+bytes.count].elementsEqual(bytes)
            }
            guard matches(12,Array("CmnD".utf8)), let start = word(0,2), let count = word(start,4),
                  start+4+count*8 <= data.count else { continue }
            let wanted = Array((name + "/icuver.res").utf8) + [0]
            for i in 0..<count {
                let toc = start+4+8*i
                guard let key = word(toc,4), matches(start+key,wanted), let relative = word(toc+4,4) else { continue }
                let resource = start+relative
                guard matches(resource+12,Array("ResB".utf8)), let header = word(resource,2) else { break }
                let base = resource+header
                guard let root = word(base,4), root >> 28 == 5, let keysEnd = word(base+8,4) else { break }
                let units = base+keysEnd*4, table = units+2*(root & 0x0fff_ffff)
                guard let entries = word(table,2), table+2+4*entries <= data.count else { break }
                for entry in 0..<entries {
                    guard let key = word(table+2+2*entry,2), matches(base+key,Array("ICUVersion".utf8)+[0]),
                          let value = word(table+2+2*(entries+entry),2) else { continue }
                    var offset = units+value*2, digits: [UInt8] = []
                    while digits.count < 32, let c = word(offset,2), (48...57).contains(c) || c == 46 {
                        digits.append(UInt8(c)); offset += 2
                    }
                    let version = String(decoding:digits,as:UTF8.self).split(separator:".")
                    if version.count >= 2, Int(version[0]) == major, let minor = Int(version[1]) { return (major,minor) }
                }
            }
        }
        return nil
    }()
}

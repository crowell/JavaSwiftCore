private extension String {
    var asciiLetters: Bool { !isEmpty && utf8.allSatisfy { (97...122).contains($0) } }
    var asciiDigits: Bool { !isEmpty && utf8.allSatisfy { (48...57).contains($0) } }
    var isVariant: Bool { (5...8).contains(count) || count == 4 && utf8.first.map { (48...57).contains($0) } == true }
    var titleCase: String { prefix(1).uppercased() + dropFirst().lowercased() }
}

struct LocaleIdentifier {
    var language: String, script: String?, region: String?, variants: [String]
    // Intl.Locale keeps the ICU region subtag for region-based queries even
    // when converting its locale ID back to BCP 47 uses a territory alias.
    var regionSubtag: String?
    var languageSubtag: String?
    var extensions: [String: [String]] = [:]
    var keywords: [String: String] = [:]
    var attributes: Set<String> = []
    var base: String { ([language] + [script, region].compactMap { $0 } + variants).joined(separator: "-") }
    var identifier: String {
        var pieces = extensions
        let unicode = attributes.sorted() + keywords.keys.sorted().flatMap { k in
            let value = keywords[k] ?? ""
            return value.isEmpty || value == "true" ? [k] : [k,value]
        }
        if !unicode.isEmpty { pieces["u"] = unicode }
        var result = base
        let keys = pieces.keys.filter { $0 != "x" }.sorted() + (pieces["x"] == nil ? [] : ["x"])
        for key in keys { result += "-" + key + "-" + (pieces[key] ?? []).joined(separator: "-") }
        return result
    }
    static func list(_ text: String?) -> [String] { text?.split(separator: " ").map(String.init) ?? [] }

    // The Cocoa shell resolves AppleLanguages through the legacy bundle
    // localization tables before Intl constructs a default-locale service.
    static func shellLocalization(_ language: String) throws -> Self {
        let identifier = HostText.localeBaseIdentifier(language) ?? language
        guard let tag = try? Self(identifier) else { return try Self("en") }
        let rawLanguage = language.prefix { $0 != "-" && $0 != "_" }.lowercased()
        let legacyLanguage = ShellLocaleData.localizations[rawLanguage] == nil ? tag.language : rawLanguage
        let component = tag.script ?? tag.region ?? tag.variants.first
        let specific = component.flatMap { ShellLocaleData.localizations[legacyLanguage + "-" + $0] }
        let name = specific ?? ShellLocaleData.localizations[legacyLanguage] ?? "en"
        var result = try Self(name)
        // Some legacy territories are exposed verbatim by resolvedOptions().
        if let region = name.split(separator:"-").dropFirst().first, region.count == 2 {
            result.region = String(region)
        }
        return result
    }

    init(_ text: String, maximumBytes: Int? = 4096, forLocaleObject: Bool = false) throws {
        if let maximumBytes, text.utf8.count > maximumBytes { throw Problem.js("RangeError") }
        guard !text.isEmpty, text.utf8.allSatisfy({ $0 == 45 || (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) }) else { throw Problem.js("RangeError") }
        let parts = text.lowercased().split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ (1...8).contains($0.count) }) else { throw Problem.js("RangeError") }
        var i = 0
        func baseParts() throws -> (String, String?, String?, [String]) {
            guard i < parts.count, parts[i].asciiLetters, [2,3,5,6,7,8].contains(parts[i].count) else { throw Problem.js("RangeError") }
            let lang = parts[i]; i += 1
            var script: String?, region: String?, variants: [String] = []
            if i < parts.count, parts[i].count == 4 && parts[i].asciiLetters { script = parts[i].titleCase; i += 1 }
            if i < parts.count, parts[i].count == 2 && parts[i].asciiLetters || parts[i].count == 3 && parts[i].asciiDigits { region = parts[i].uppercased(); i += 1 }
            var seenVariants = Set<String>()
            while i < parts.count && parts[i].isVariant {
                guard seenVariants.insert(parts[i]).inserted else { throw Problem.js("RangeError") }
                variants.append(parts[i]); i += 1
            }
            return (lang, script, region, variants)
        }
        (language,script,region,variants) = try baseParts()
        var singletons: Set<String> = []
        while i < parts.count {
            let key = parts[i]; i += 1
            guard key.count == 1, singletons.insert(key).inserted, i < parts.count else { throw Problem.js("RangeError") }
            if key == "x" { extensions[key] = Array(parts[i...]); break }
            let start = i
            switch key {
            case "u":
                while i < parts.count && parts[i].count >= 3 { attributes.insert(parts[i]); i += 1 }
                while i < parts.count && parts[i].count == 2 {
                    let k = parts[i]
                    guard String(k.suffix(1)).asciiLetters else { throw Problem.js("RangeError") }; i += 1
                    let first = i
                    while i < parts.count && parts[i].count >= 3 { i += 1 }
                    if keywords[k] == nil { keywords[k] = Self.keyword(k, parts[first..<i].joined(separator: "-")) }
                }
            case "t":
                if i < parts.count && parts[i].asciiLetters { _ = try baseParts() }
                while i < parts.count && parts[i].count != 1 {
                    let k = parts[i]; i += 1
                    guard k.count == 2, String(k.prefix(1)).asciiLetters, String(k.suffix(1)).asciiDigits else { throw Problem.js("RangeError") }
                    let first = i
                    while i < parts.count && parts[i].count >= 3 { i += 1 }
                    guard i != first else { throw Problem.js("RangeError") }
                }
                // ICU validates the transformed extension but keeps its field order and contents.
                extensions[key] = Array(parts[start..<i])
            default:
                while i < parts.count && parts[i].count >= 2 { i += 1 }
                extensions[key] = Array(parts[start..<i])
            }
            guard i > start else { throw Problem.js("RangeError") }
        }
        let inputRegion = region, inputLanguage = language
        canonicalize()
        if forLocaleObject, ICULanguageSubtags.languages[inputLanguage] != nil {
            languageSubtag = inputLanguage
        }
        if forLocaleObject, region != nil, let inputRegion, LocaleData.territoryAliases[inputRegion.lowercased()] != nil {
            regionSubtag = inputRegion
        }
    }

    static func keyword(_ key: String, _ value: String) -> String {
        if value == "yes" { return "true" }
        if key == "rg" || key == "sd" { return value }
        return LocaleData.keywordAliases[key + ":" + value] ?? value
    }

    mutating func canonicalize() {
        let fields = ([language] + [script,region].compactMap { $0 } + variants).map { $0.lowercased() }
        // ICU applies registered whole-tag and prefix replacements before serializing
        // deprecated individual language and region codes. CLDR has additional aliases.
        if fields.count > 1 {
            for count in stride(from:min(fields.count,4),through:2,by:-1) {
                let key = fields.prefix(count).joined(separator:"-")
                if let preferred = ICULanguageSubtags.tags[key] {
                    let newTag = ([preferred] + fields.dropFirst(count)).joined(separator:"-")
                    if let parsed = try? Self(newTag) {
                        language = parsed.language; script = parsed.script
                        region = parsed.region; variants = parsed.variants
                    }
                    break
                }
            }
        }
        if language == "hy", script == nil, region == nil {
            if variants == ["arevela"] { variants = [] }
            if variants == ["arevmda"] { language = "hyw"; variants = [] }
        }
        language = ICULanguageSubtags.isoLanguages[language] ?? language
        language = ICULanguageSubtags.languages[language] ?? language
        if let r = region, let preferred = ICULanguageSubtags.regions[r] { region = preferred }
        variants.sort()
    }

    private func likelyFields() -> [String] {
        let candidates = [[language,script,region], [language,region], [language,script], [language]]
        for candidate in candidates {
            let key = candidate.compactMap { $0 }.joined(separator: "-")
            if let likely = LocaleData.likely[key] { return likely.split(separator: "-").map(String.init) }
        }
        return []
    }
    func maximized() -> Self {
        var tag = self
        tag.regionSubtag = nil
        tag.languageSubtag = nil
        let likely = likelyFields()
        if likely.count == 3 {
            if language == "und" { tag.language = likely[0] }
            if script == nil || script == "Zzzz" { tag.script = likely[1] }
            if region == nil || region == "ZZ" { tag.region = likely[2] }
        }
        return tag
    }
    func minimized() -> Self {
        let full = maximized()
        for pair in [(nil as String?,nil as String?), (nil,full.region), (full.script,nil)] {
            var tag = full; tag.script = pair.0; tag.region = pair.1
            let test = tag.maximized()
            if test.language == full.language && test.script == full.script && test.region == full.region { return tag }
        }
        return full
    }
}

private let dateFieldCodes = [
    "era": "era", "year": "year", "quarter": "quarter", "month": "month",
    "weekOfYear": "week", "weekday": "weekday", "day": "day", "dayPeriod": "dayperiod",
    "hour": "hour", "minute": "minute", "second": "second", "timeZoneName": "zone"
]

extension IntlService {
    private func displayLabel(_ key: String) -> String? {
        var locale = tag.base
        var seen: Set<String> = []
        while seen.insert(locale).inserted {
            if let text = LocaleData.displayNames[locale + ":" + key] { return text }
            if locale == "root" { break }
            if let parent = LocaleData.parents[locale] { locale = parent }
            else if let dash = locale.lastIndex(of: "-") { locale = String(locale[..<dash]) }
            else { locale = "root" }
        }
        return nil
    }

    private func nameFor(_ type: String, code: String) -> String? {
        if string("style") != "long", let short = displayLabel(type + ":" + code + ":short") { return short }
        return displayLabel(type + ":" + code) ?? HostText.localizedCode(code, type: type, locale: tag.base)
    }

    private func languageName(_ id: LocaleIdentifier) -> String? {
        let lang = id.language
        var script = id.script, region = id.region
        var base: String?
        if string("languageDisplay") == "dialect" {
            let candidates = [(script, region), (script, nil), (nil, region)]
            for (s, r) in candidates where s != nil || r != nil {
                let code = ([lang] + [s, r].compactMap { $0 }).joined(separator: "-")
                if let v = nameFor("language", code: code) {
                    base = v
                    if s != nil { script = nil }
                    if r != nil { region = nil }
                    break
                }
            }
        }
        guard let base = base ?? nameFor("language", code: lang) else { return nil }
        var details: [String] = []
        if let script {
            guard let label = nameFor("script", code: script) else { return nil }
            details.append(label)
        }
        if let region {
            guard let label = nameFor("region", code: region) else { return nil }
            details.append(label)
        }
        for variant in id.variants {
            guard let label = displayLabel("variant:" + variant.uppercased()) else { return nil }
            details.append(label)
        }
        guard var suffix = details.first else { return base }
        if string("languageDisplay") == "standard", string("style") == "long",
           let composed = HostText.localizedCode(id.base,type:"locale",locale:tag.base) { return composed }
        let separator = displayLabel("localeSeparator") ?? "{0}, {1}"
        for detail in details.dropFirst() { suffix = HostText.combine(separator, suffix, detail) }
        return HostText.combine(displayLabel("localePattern") ?? "{0} ({1})", base, suffix)
    }

    func displayName(_ raw: String, in realm: JavaScriptRealm) throws -> Value {
        let type = string("type"), style = string("style")
        let letters = raw.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) }
        let digits = raw.utf8.allSatisfy { (48...57).contains($0) }
        let code: String, label: String?
        switch type {
        case "language":
            guard !raw.split(separator: "-").contains(where: { $0.utf8.count == 1 }) else { throw realm.rangeError("argument is not a language id") }
            guard let language = try? LocaleIdentifier(raw) else { throw realm.rangeError("argument is not a language id") }
            code = language.base
            label = languageName(language)
        case "region":
            guard letters && raw.utf8.count == 2 || digits && raw.utf8.count == 3 else { throw realm.rangeError("argument is not a region subtag") }
            code = raw.uppercased()
            label = nameFor(type, code: code)
        case "script":
            guard letters && raw.utf8.count == 4 else { throw realm.rangeError("argument is not a script subtag") }
            code = raw.prefix(1).uppercased() + raw.dropFirst().lowercased()
            label = nameFor(type, code: code)
        case "currency":
            guard letters && raw.utf8.count == 3 else { throw realm.rangeError("argument is not a well-formed currency code") }
            code = raw.uppercased()
            let full = HostText.localizedCode(code, type: type, locale: tag.base)
            if style == "long" { label = full }
            else {
                label = (style == "narrow" ? displayLabel("currency:" + code + ":narrow") : nil)
                    ?? displayLabel("currency:" + code + ":short") ?? full.map { _ in code }
            }
        case "calendar":
            let segments = raw.split(separator: "-", omittingEmptySubsequences: false)
            guard !segments.isEmpty, segments.allSatisfy({ (3...8).contains($0.utf8.count) &&
                $0.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) }
            }) else { throw realm.rangeError("argument is not a calendar code") }
            code = raw.lowercased()
            label = HostText.localizedCode(code,type:type,locale:tag.base) ?? displayLabel("calendar:" + code)
        case "dateTimeField":
            guard let field = dateFieldCodes[raw] else { throw realm.rangeError("argument is not a dateTimeField code") }
            code = raw
            let prefix = "field:" + field
            label = (style == "narrow" ? displayLabel(prefix + "-narrow") : nil)
                ?? (style != "long" ? displayLabel(prefix + "-short") : nil) ?? displayLabel(prefix)
        default: throw InterpreterFault.invalidProgram
        }
        if let label { return .string(Units(label.utf16)) }
        return string("fallback") == "none" ? .undefined : .string(Units(code.utf16))
    }
}

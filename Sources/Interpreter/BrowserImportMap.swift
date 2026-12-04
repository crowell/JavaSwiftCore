// Import maps live with the browser realm. WebCore supplies its URL parser so
// module addresses follow the same URL rules as requests and security checks.
struct BrowserImportMap {
    typealias ParseURL = (_ input: String, _ base: String?) -> String?
    typealias Report = (_ message: String, _ isError: Bool) -> Void

    private enum Address {
        case blocked
        case url(String)
    }
    private typealias Rules = [Units: Address]
    private var imports: Rules = [:]
    private var scopes: [Units: Rules] = [:]
    private var integrity: [Units: Units] = [:]
    // Keep successful resolutions only. A later map cannot redirect a module
    // already resolved by that referrer, including through a package prefix.
    private var resolved: [Units: Set<Units>] = [:]

    private static func urlLike(_ input: String, base: String, parse: ParseURL) -> String? {
        let bytes = input.utf8
        if bytes.first == 47 || bytes.starts(with: [46, 47]) || bytes.starts(with: [46, 46, 47]) {
            return parse(input, base)
        }
        return parse(input, nil)
    }

    private static func isPackageMatch(_ rule: Units, _ specifier: Units) -> Bool {
        rule == specifier || (rule.last == 47 && specifier.starts(with: rule))
    }

    private static func scopeMatches(_ scope: Units, _ base: Units) -> Bool {
        scope == base || (scope.last == 47 && base.starts(with: scope))
    }

    private static func match(_ rules: Rules, key: Units, allowPrefix: Bool, parse: ParseURL) -> Address? {
        if let exact = rules[key] { return exact }
        guard allowPrefix, let prefix = rules.keys.filter({ $0.last == 47 && key.starts(with: $0) })
            .max(by: { $0.count < $1.count }), let entry = rules[prefix] else { return nil }
        guard case .url(let address) = entry,
              let url = parse(String(decoding: key.dropFirst(prefix.count), as: UTF16.self), address),
              url.utf8.starts(with: address.utf8) else { return .blocked }
        return .url(url)
    }

    mutating func resolve(_ input: Units, base: String, remember: Bool, parse: ParseURL) -> String? {
        let url = Self.urlLike(String(decoding: input, as: UTF16.self), base: base, parse: parse)
        let key = url.map { Units($0.utf16) } ?? input, referrer = Units(base.utf16)
        let allowPrefix = url.map { value in
            ["ftp:", "file:", "http:", "https:", "ws:", "wss:"].contains { value.utf8.starts(with: $0.utf8) }
        } ?? true
        var match: Address?
        for scope in scopes.keys.filter({ Self.scopeMatches($0, referrer) }).sorted(by: { $0.count > $1.count }) {
            if let rules = scopes[scope], let result = Self.match(rules, key: key, allowPrefix: allowPrefix, parse: parse) {
                match = result
                break
            }
        }
        let result = match ?? Self.match(imports, key: key, allowPrefix: allowPrefix, parse: parse) ?? url.map(Address.url)
        guard case .url(let address) = result else { return nil }
        if remember { recordResolution(key, from: referrer) }
        return address
    }

    mutating func recordResolution(_ key: Units, from referrer: Units) {
        resolved[referrer, default: []].insert(key)
    }

    func integrityForURL(_ url: String) -> Units? { integrity[Units(url.utf16)] }

    private static func object(_ value: Value, in realm: JavaScriptRealm) throws -> PropertyStorage {
        guard case .object(let id) = value, realm.heap[id].arrayLength == nil else { throw Problem.js("TypeError") }
        return realm.heap[id].values
    }

    private static func normalize(_ object: PropertyStorage, base: String, parse: ParseURL, report: Report) -> Rules {
        var rules: Rules = [:]
        for case .string(let key) in object.keys {
            guard !key.isEmpty else { report("Empty import map key", false); continue }
            let name = String(decoding: key, as: UTF16.self)
            let normalized = Self.urlLike(name, base: base, parse: parse).map { Units($0.utf16) } ?? key
            guard case .string(let value) = object[.string(key)],
                  let address = Self.urlLike(String(decoding: value, as: UTF16.self), base: base, parse: parse),
                  key.last != 47 || address.utf8.last == 47 else {
                report("Invalid import map address for " + name, false)
                rules[normalized] = .blocked
                continue
            }
            rules[normalized] = .url(address)
        }
        return rules
    }

    private static func merge(_ new: Rules, into old: inout Rules, resolved: Set<Units>, report: Report) {
        for (key, address) in new {
            if old[key] != nil || resolved.contains(where: { isPackageMatch(key, $0) }) {
                report("Ignored conflicting import map rule for " + String(decoding: key, as: UTF16.self), false)
            } else {
                old[key] = address
            }
        }
    }

    static func parse(_ source: Units, base: String, realm: JavaScriptRealm, parse: ParseURL, report: Report) -> Self? {
        // Use the interpreter's intrinsic parser and read own data properties.
        // A page may replace JSON.parse or install getters on Object.prototype.
        func dictionary(_ object: PropertyStorage, _ key: String) throws -> PropertyStorage {
            guard let value = object[.string(Units(key.utf16))] else { return PropertyStorage() }
            return try Self.object(value, in: realm)
        }
        do {
            let root = try Self.object(realm.jsonMethod("JSON.parse", [.string(source)]), in: realm)
            let importObject = try dictionary(root, "imports")
            let scopeObject = try dictionary(root, "scopes")
            let integrityObject = try dictionary(root, "integrity")
            let newImports = Self.normalize(importObject, base: base, parse: parse, report: report)
            var newScopes: [Units: Rules] = [:]
            for case .string(let key) in scopeObject.keys {
                guard let value = scopeObject[.string(key)] else { continue }
                let rules = try Self.object(value, in: realm)
                let name = String(decoding: key, as: UTF16.self)
                guard let scope = parse(name, base) else { report("Invalid import map scope " + name, false); continue }
                newScopes[Units(scope.utf16)] = Self.normalize(rules, base: base, parse: parse, report: report)
            }
            // All required dictionaries passed validation. Commit the map atomically.
            var newIntegrity: [Units: Units] = [:]
            for case .string(let key) in integrityObject.keys {
                let name = String(decoding: key, as: UTF16.self)
                guard let url = Self.urlLike(name, base: base, parse: parse),
                      case .string(let value) = integrityObject[.string(key)] else {
                    report("Invalid import map integrity entry for " + name, true)
                    continue
                }
                newIntegrity[Units(url.utf16)] = value
            }
            return Self(imports: newImports, scopes: newScopes, integrity: newIntegrity)
        } catch {
            report("Invalid import map JSON or dictionary", true)
            return nil
        }
    }

    mutating func merge(_ new: Self, report: Report) {
        for (scope, rules) in new.scopes {
            var used = Set<Units>()
            for (referrer, keys) in resolved where Self.scopeMatches(scope, referrer) { used.formUnion(keys) }
            Self.merge(rules, into: &scopes[scope, default: [:]], resolved: used, report: report)
        }
        for (url, value) in new.integrity {
            if integrity[url] == nil { integrity[url] = value }
            else { report("Ignored duplicate import map integrity entry for " + String(decoding: url, as: UTF16.self), false) }
        }
        let used = resolved.values.reduce(into: Set<Units>()) { $0.formUnion($1) }
        Self.merge(new.imports, into: &imports, resolved: used, report: report)
    }
}

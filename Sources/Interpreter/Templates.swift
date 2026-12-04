// Each syntactic occurrence owns a distinct site, retained across calls to functions
// compiled from this program. A fresh parse (including eval) creates new sites.
final class TemplateSite {
    let cooked: [Value]
    let raw: [Value]
    init(cooked: [Value], raw: [Value]) { self.cooked = cooked; self.raw = raw }
}

extension JavaScriptRealm {
    func templateObject(_ site: TemplateSite) throws -> Value {
        let key = ObjectIdentifier(site)
        if let (_, value) = templateSites[key] { return value }
        let cooked = makeArray(site.cooked), raw = makeArray(site.raw)
        guard let id = objectID(cooked) else { throw InterpreterFault.invalidProgram }
        heap[id].hidden("raw", raw)
        _ = try native("Object.freeze", .undefined, [raw], construct: false)
        _ = try native("Object.freeze", .undefined, [cooked], construct: false)
        templateSites[key] = (site, cooked)
        return cooked
    }
}

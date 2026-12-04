import Testing
@testable import Interpreter

@Test func contentRulesUseLegacyEscapesAndReportUnsupportedAtoms() throws {
    func tokens(_ pattern: String) throws -> [Int] {
        var parser = try ContentRulePattern(Units(pattern.utf16))
        var values: [Int] = []
        try parser.parse { kind, first, last in
            values.append(kind.rawValue)
            if kind == .character { values.append(Int(first)) }
            if kind == .classRange { values += [Int(first), Int(last)] }
        }
        return values
    }
    let literal = WebKitFilterToken.character.rawValue
    #expect(try tokens(#"(a)\1"#) == [WebKitFilterToken.beginGroup.rawValue, literal, 97, WebKitFilterToken.endGroup.rawValue, literal, 1])
    #expect(try tokens(#"[a-c\d]"#) == [WebKitFilterToken.beginClass.rawValue, WebKitFilterToken.classRange.rawValue, 97, 99, WebKitFilterToken.unsupportedClassMember.rawValue])
    #expect(try tokens(#"(?<A>a)\k<A>"#).last == WebKitFilterToken.backReference.rawValue)
    #expect(throws: (any Error).self) { _ = try tokens(#"\k<A>(?<A>a)"#) }
    let open = String(repeating: "(", count: 100)
    let close = String(repeating: ")", count: 100)
    #expect(try tokens(open + "(?<A>x)|(?<A>y)" + close).contains(WebKitFilterToken.disjunction.rawValue))
    #expect(throws: (any Error).self) { _ = try tokens("(?:(?<A>x)|y)(?<A>z)") }
    #expect(throws: (any Error).self) { _ = try tokens("(?<A>x)(?:y|(?<A>z))") }
    #expect(try tokens("a{1,4294967294}").last == WebKitFilterToken.invalidQuantifier.rawValue)
    #expect(try tokens("a{1,4294967295}").last == WebKitFilterToken.plus.rawValue)
    #expect(try tokens("a{0,18446744073709551616}").last == WebKitFilterToken.star.rawValue)
    #expect(throws: (any Error).self) { _ = try tokens("a{18446744073709551616,}") }
    #expect(try tokens("a{0,2}").last == WebKitFilterToken.invalidQuantifier.rawValue)
    #expect(throws: (any Error).self) { _ = try tokens("(?=a)(") }
}

@Test func contentRulesParseNestedGroupsWithoutRecursingOnTheHostStack() throws {
    let depth = 12_000
    var parser = try ContentRulePattern(Units((String(repeating: "(", count: depth) + "a" + String(repeating: ")", count: depth)).utf16))
    var opens = 0, closes = 0
    try parser.parse { token, _, _ in
        if token == .beginGroup { opens += 1 }
        if token == .endGroup { closes += 1 }
    }
    #expect(opens == depth)
    #expect(closes == depth)
}

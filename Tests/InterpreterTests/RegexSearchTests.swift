import Testing
@testable import Interpreter

@Test func fixedWidthSearchAgreesWithCapturingMatcher() throws {
    let word = String(repeating: "a", count: 31)
    let patterns = ["ab|bc", "a.*b|s", "K.*z|[s-z]", "a.*|", "a|^b", "aaa|aab", "[ab]s|k[a-z]", word + "b|" + word + "c",
                    String(repeating: "a", count: 64), String(repeating: "a", count: 65)]
    let texts = ["", "aabc", "aaaaab", "xſsKz", "😀aſKz", "x" + word + "c",
                 String(repeating: "a", count: 65)]
    for pattern in patterns {
        for flagText in ["", "i", "u", "iu"] {
            let flags = Units(flagText.utf16)
            let plain = try JSRegExp(Units(pattern.utf16), flags)
            // The capture forces the general matcher while preserving the whole match.
            let capture = try JSRegExp(Units(("(" + pattern + ")").utf16), flags)
            for text in texts {
                let input = RXInput(Units(text.utf16), unicode: plain.flags.unicode)
                for offset in 0...text.utf16.count + 1 {
                    for sticky in [false, true] {
                        let expected = try capture.match(input, at: offset, sticky: sticky)
                        let actual = try plain.match(input, at: offset, sticky: sticky)
                        #expect(actual == expected.map { [$0[0]] })
                    }
                }
            }
        }
    }
}

@Test func consumingUnicodeSearchStartsAtACodePointBoundary() throws {
    let input = RXInput(Units("😀a".utf16), unicode: true)
    for pattern in [".", "[^k]", "[^k]|a", "😀", "aa|bb"] {
        let regex = try JSRegExp(Units(pattern.utf16), Units("u".utf16))
        #expect(try regex.match(input, at: 1, sticky: true) == nil)
        let expected: [Range<Int>?]? = [".", "[^k]", "[^k]|a"].contains(pattern) ? [2..<3] : nil
        #expect(try regex.match(input, at: 1, sticky: false) == expected)
    }
}

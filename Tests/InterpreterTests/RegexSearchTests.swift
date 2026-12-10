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

@Test func fastRegExpFlagsRespectOverridesAndCoercionOrder() throws {
    let result = try JavaScriptRealm().evaluate("""
        "use strict";
        const re = new RegExp("(?<x>a)", "ymid");
        if (re.flags !== "dimy") throw "order";
        re.lastIndex = 1;
        let m = "Ba".match(re);
        if (re.lastIndex !== 2 || m.index !== 1 || m.input !== "Ba" ||
            m.groups.x !== "a" || m.indices.groups.x.join() !== "1,2" ||
            RegExp.$1 !== "a") throw "sticky";
        if ("Ba".match(re) !== null || re.lastIndex !== 0) throw "reset";
        const r = /a/;
        let n = 0;
        r.lastIndex = { valueOf(){ ++n; return 0; } };
        if ("ab".match(r)[0] !== "a" || n !== 1) throw "coercion";
        Object.defineProperty(r, "ignoreCase", {get(){ ++n; return true; }});
        if (r.flags !== "i" || n !== 2) throw "instance";
        Object.defineProperty(RegExp.prototype, "global", {get(){ ++n; return false; }});
        if (/a/g.flags !== "" || n !== 3) throw "prototype";
        RegExp.prototype.exec = function(s) { ++n; return [s, "custom"]; };
        if ("x".match(/x/)[1] !== "custom" || n !== 5) throw "exec";
        RegExp.prototype[Symbol.match] = function(s){ return "observed:"+s; };
        if ("x".match(/x/) !== "observed:x") throw "protocol";
        """)
    #expect(result.kind == "return")
}

@Test func genericRegExpFlagsReadAllPropertiesInOrder() throws {
    let result = try JavaScriptRealm().evaluate("""
        const get = Object.getOwnPropertyDescriptor(RegExp.prototype,"flags").get;
        let log = [];
        const p = new Proxy({}, {get(o, k) { log.push(k); return true; }});
        if (get.call(p)!=="dgimsuvy") throw "generic";
        if (log.join()!=="hasIndices,global,ignoreCase,multiline,dotAll,unicode,unicodeSets,sticky") throw "order";
        const r = /x/i;
        Object.setPrototypeOf(r, {dotAll:true});
        if (get.call(r)!=="s") throw "prototype";
        const alt = /x/;
        Object.defineProperty(alt, Symbol.match, {get(){ throw 42; }});
        try { "x".match(alt); throw "missed"; } catch(e) { if(e!==42) throw e; }
        """)
    #expect(result.kind == "return")
}

@Test func unicodeEmptyMatchesKeepTheExactLastIndexInsideAPair() throws {
    let result = try JavaScriptRealm().evaluate("""
        function atOne(re) { re.lastIndex=1; return re.exec("😀x"); }
        let empty = atOne(/(a*)/duy);
        if (!empty || empty.index !== 1 || empty.indices[0].join() !== "1,1" ||
            empty.indices[1].join() !== "1,1") throw "empty";
        if (atOne(/.?/uy)[0] !== "" || atOne(/./uy) !== null || atOne(/./ug).index !== 2) throw "consume";
        if (atOne(/$/umy) !== null || atOne(/(?=.)/uy) !== null || atOne(/(?!.)/uy).index !== 1) throw "assert";
        if (atOne(/(?<=.)/uy).index !== 1 || atOne(/(?<=😀)/ug).index !== 2) throw "behind";
        """)
    #expect(result.kind == "return")
}

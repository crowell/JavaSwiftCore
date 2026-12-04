import Testing
@testable import Interpreter

@Test func virtualUTF16RangesPreserveOffsetsAndHashEquality() {
    let pattern: Units = [0xd800, 0, 120, 0xdc00, 51]
    let large = pattern.repeated(to:160_000_003)
    #expect(large.count == 160_000_003)
    let middle = large.sliced(67_800_003..<67_805_117)
    let flat = Units((67_800_003..<67_805_117).map { pattern[$0 % 5] })
    #expect(middle == flat)
    #expect([middle: 19][flat] == 19)
    var modified = middle
    modified[2581] = 22
    #expect(modified != flat)
    #expect(middle == flat)
    var joined = Units()
    var expected: [UInt16] = []
    for i in 0..<4096 {
        let part = pattern.sliced((i % pattern.count)..<pattern.count)
        joined = i % 3 == 0 ? part + joined : joined + part
        if i % 3 == 0 { expected.insert(contentsOf:part,at:0) }
        else { expected.append(contentsOf:part) }
    }
    #expect(Array(joined) == expected)
    #expect(joined.sliced(159..<288) == Units(expected[159..<288]))
}

@Test func largeGuestStringsExposeTheirUTF16LengthAndContents() throws {
    let result = try evaluate("""
        const p = String.fromCharCode(0xd800, 99);
        const s = p.repeat(24 * 1024 * 1024);
        const t = "Z".padStart(s.length + 2, p);
        if (s.length !== 50331648 || t.length !== s.length + 2) throw "length";
        if (s.charCodeAt(s.length - 2) !== 0xd800 || s.at(-1) !== "c") throw "index";
        if (s.slice(-5) !== "c" + p + p || t.slice(-3) !== "c" + p[0] + "Z") throw "slice";
        if ((s + "X") >= (s + "Y") || s !== p.repeat(s.length / 2)) throw "comparison";
        const bag = new Map([[s, 17]]);
        if (bag.get(s.slice(0, 2) + s.slice(2)) !== 17) throw "key";
        try { s.repeat(50); throw "missing length error"; } catch (e) { if (!(e instanceof RangeError)) throw e; }
        """)
    #expect(result.kind == "return")
}

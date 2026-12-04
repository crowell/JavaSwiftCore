import Testing
@testable import Interpreter

@Test func bigIntegerStringConversionsCrossLimbBoundaries() throws {
    let hex = "800000010000000000ffffff00000000deadbeef"
    let parsed = try BigInteger.parse(Units(("0x"+hex).utf16))
    let integer = try #require(parsed)
    for (radix, prefix) in [(2,"0b"),(8,"0o"),(10,""),(16,"0x")] {
        let digits = integer.string(radix:UInt32(radix))
        #expect(try BigInteger.parse(Units((prefix+digits).utf16)) == integer)
    }
    #expect(integer.string(radix:16) == hex)
}

@Test func bigIntegerMaximumIsVisibleToGuestCode() throws {
    let result = try JavaScriptRealm().evaluate("""
        const maxBit = 2n ** 1048575n;
        if (maxBit !== (1n << 1048575n) || maxBit.toString(16).length !== 262144) throw "boundary";
        if ((-1n) ** (2n ** 100n) !== 1n) throw "unit base";
        for (const make of [()=>maxBit << 1n, ()=>2n**1048576n, ()=>BigInt.asUintN(1048577,-1n)]) {
            try { make(); throw "missing exception"; } catch(e) {
                if (!(e instanceof RangeError) || e.message !== "Out of memory: BigInt generated from this operation is too big") throw e;
            }
        }
        """)
    #expect(result.kind == "return")
}

@Test func bigIntegerDivisionPreservesSignedQuotientsAndRemainders() throws {
    var state: UInt32 = 42
    func limbs(_ count: Int) -> [UInt32] {
        (0..<count).map { _ in
            state = state &* 1664525 &+ 1013904223
            return state
        }
    }
    for i in 1...200 {
        let numerator = BigInteger(limbs(1 + i % 41),negative:i % 2 == 0)
        let denominator = BigInteger(limbs(1 + i % 13),negative:i % 3 == 0)
        let (quotient,remainder) = try numerator.divided(denominator)
        let combined = try quotient.times(denominator).adding(remainder)
        #expect(combined == numerator)
        #expect(remainder.magnitude < denominator.magnitude)
        #expect(remainder.isZero || remainder.negative == numerator.negative)
    }
}

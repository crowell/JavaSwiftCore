import Testing
@testable import Interpreter

@Test func largeJoinsPreserveHolesAndObservableConversions() throws {
    let realm = JavaScriptRealm()
    let result = try realm.evaluate("""
        const sparse = Array(2_000_001);
        sparse[2] = "b";
        const text = sparse.join("-");
        if (text.length !== 2_000_001 || text.slice(0,5) !== "--b--") throw "holes";
        const change = Array(5000);
        change[0] = {toString(){change[4999]="last";return "first"}};
        if (change.join("") !== "firstlast") throw "mutation";
        const parent = Object.create(Array.prototype);
        Object.defineProperty(parent, 77, {get(){change[4999]="new";return "middle"}});
        Object.setPrototypeOf(change,parent);
        if (change.join("") !== "firstmiddlenew") throw "inherited getter";
        """)
    #expect(result.kind == "return")
}

@Test func sparseEncodingPreservesByteGroupsAtPageBoundaries() throws {
    let result = try JavaScriptRealm().evaluate("""
        const storage = new ArrayBuffer(40_000_000);
        const bytes = new Uint8Array(storage, 1, 8_000_003);
        bytes[4094] = 255;
        bytes[bytes.length-1] = 251;
        const hex = bytes.toHex();
        if(hex.length !== 16_000_006 || hex.slice(8187,8191) !== "0ff0" || !hex.endsWith("fb")) throw "hex";
        const b64 = bytes.toBase64();
        if (b64.length !== 10_666_672 || b64.slice(5456,5460) !== "AAD/" || b64.slice(-4) !== "APs=") throw "base64";
        """)
    #expect(result.kind == "return")
}

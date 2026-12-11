import Testing
@testable import Interpreter

@Test func repeatedShapesSurviveBurstsOfDistinctKeys() {
    let base = FieldLayout()
    for i in 0..<3500 { _ = base.adding(.string(Units("k\(i)".utf16))) }
    let hot = PropertyKey.string(Units("repeated".utf16))
    for _ in 0..<8 { _ = base.adding(hot) }
    let result = base.adding(hot)
    #expect(result?.offsets[hot] == 0)
    #expect(result === base.adding(hot))
    #expect(base.adding(.string(Units("0".utf16))) == nil)
}

@Test func transitionAdmissionPreservesOwnKeysAndPrototypeChecks() {
    let result = try? JavaScriptRealm().evaluate("""
        for (let i=0;i<4000;i++) { let x={}; x["cold"+i]=1 }
        let n=0, proto={};
        function record(i) { let x=Object.create(proto); x.keep=i; x.next=i+1; return x }
        for(let i=0;i<100;i++) {
            let x=record(i);
            if(Object.keys(x).join()!=="keep,next" || x.keep!==i || x.next!==i+1) throw 1;
            delete x.keep; x.keep=3;
            if(Object.keys(x).join()!=="next,keep" || x.keep!==3) throw 2;
        }
        Object.defineProperty(proto,"keep",{set(v){ n+=v },get(){return 12}});
        let y=record(7);
        if(n!==7 || y.keep!==12 || Object.hasOwn(y,"keep"))throw 3;
        Object.defineProperty(y,"next",{get(){return 41}});
        if(y.next!==41)throw 4;
        """)
    #expect(result?.kind == "return")
}

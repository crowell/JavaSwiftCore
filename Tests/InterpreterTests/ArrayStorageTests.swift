import Testing
@testable import Interpreter

@Test func denseSearchRespectsConversionHolesAndIdentity() throws {
    let result = try JavaScriptRealm().evaluate("""
        "use strict";
        const item={}, twin={}, values=[false,0,NaN,item,1n,"1",undefined,null];
        if (values.indexOf(-0)!==1 || values.indexOf(NaN)!==-1 || !values.includes(NaN)
            || values.indexOf(item)!==3 || values.includes(twin) || values.indexOf(1n)!==4
            || values.indexOf("1")!==5 || values.indexOf(undefined,-2)!==6) throw "types";
        const nums=Array.from({length:128},(_,i)=>i);
        nums[87]=NaN;
        if (nums.indexOf(NaN)!==-1 || !nums.includes(NaN,-44) || nums.includes(NaN,88)) throw "numbers";
        let calls=0;
        const start={valueOf(){ ++calls; nums[3]=42; nums.push(1024); return 0; }};
        if(nums.indexOf(42,start)!==3 || calls!==1) throw "conversion";
        const a=[1,2], append={valueOf(){a.push(3);return 0;}};
        if (a.includes(3,append)) throw "length";
        const sparse=[0,,2];
        if(sparse.indexOf(undefined)!==-1 || !sparse.includes(undefined)) throw "absent";
        Object.setPrototypeOf(sparse,{__proto__:Array.prototype,get 1(){++calls;return item;}});
        if(sparse.indexOf(item)!==1 || !sparse.includes(item) || calls!==3) throw "prototype";
        const b=[1,2,3];
        const shrink={valueOf(){b.length=1;return 0;}};
        if(b.indexOf(3,shrink)!==-1) throw "shrink";
        """)
    #expect(result.kind == "return")
}

@Test func densePopPreservesPartialFailuresAndInheritedValues() throws {
    let result = try JavaScriptRealm().evaluate("""
        "use strict";
        const a=Array.from({length:100},(_,i)=>i);
        for(let i=99;i>=0;--i) if(a.pop()!==i || a.length!==i) throw "pop";
        const b=[1,2];
        Object.defineProperty(b,"length",{writable:false});
        try { b.pop(); throw "length"; } catch(e) { if(!(e instanceof TypeError)) throw e; }
        if (b.length!==2 || 1 in b) throw "partial";
        const c=[1,2];
        Object.defineProperty(c,"1",{configurable:false});
        try { c.pop(); throw "delete"; } catch(e) { if(!(e instanceof TypeError)) throw e; }
        if (c.length!==2 || c[1]!==2) throw "kept";
        let calls=0;
        const d=[0,,];
        Object.setPrototypeOf(d,{__proto__:Array.prototype,get 1(){++calls;return 77;}});
        if(d.pop()!==77 || d.length!==1 || calls!==1) throw "inherited";
        """)
    #expect(result.kind == "return")
}

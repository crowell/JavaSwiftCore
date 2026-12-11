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

@Test func literalInitializationAcrossCallsAndBailouts() throws {
    let result = try JavaScriptRealm().evaluate("""
        "use strict";
        let calls=0;
        const obj={get x(){ ++calls; return calls; }};
        function row(x) { return [[x,0,-0],[x+1,obj.x],[,x,...[1,2],x+2]]; }
        Object.defineProperty(Array.prototype,"1",{configurable:true,set(){throw "inherited";}});
        for(let i=0; i<100; ++i) {
            const a=row(i), b=row(i+1);
            if(a===b || a[0]===b[0] || a[0][0]!==i || !Object.is(a[0][2],-0)
                || a[1][1]!==2*i+1 || b[1][1]!==2*i+2 || 0 in a[2]
                || a[2].length!==5 || a[2][4]!==i+2) throw "literal";
            const d=Object.getOwnPropertyDescriptor(a,"1");
            if(!d.enumerable || !d.writable || !d.configurable) throw "descriptor";
        }
        delete Array.prototype[1];
        if (calls!==200) throw "replayed";
        """)
    #expect(result.kind == "return")
}

@Test func packedDotsKeepOrderAndDeoptimizeBeforeWriting() throws {
    var parser = try Parser(Units("""
        function mv(m,v,out) {
            var i=0;
            for(;i<2;i++) out[i] = m[i][0]*v[0]+m[i][1]*v[1];
            return out;
        }
        function mm(a,b,out,r) {
            var j=0;
            for(;j<3;j++) out[r][j] = a[r][1]*b[0][j]+a[r][0]*b[1][j];
            return out;
        }
        """.utf16))
    let program = try parser.parse()
    for fn in program.declarations {
        #expect(fn.body.code.contains { if case .packedDotLoop = $0 { true } else { false } })
    }
    let result = try JavaScriptRealm().evaluate("""
        function mv(m,v,out) {
            var i=0;
            for(;i<2;i++) out[i] = m[i][0]*v[0]+m[i][1]*v[1];
            return out;
        }
        function mm(a,b,out,r) {
            var j=0;
            for(;j<3;j++) out[r][j] = a[r][1]*b[0][j]+a[r][0]*b[1][j];
            return out;
        }
        const a=[[1,2],[3,4]], b=[[1,2,3],[4,5,6]];
        for(let i=0;i<64;i++) {
            if(mm(a,b,[[],[]],1)[1].join()!=="16,23,30") throw "matrix";
            if(mv(a,[2,3],[]).join()!=="8,18") throw "vector";
        }
        const zero=mv([[-0,-0],[1,2]],[1,1],[]);
        if(!Object.is(zero[0],-0)) throw "sign";
        let c=[], calls=0;
        const m=[[1,2],[3,4]];
        Object.defineProperty(m[1],"1",{get(){ ++calls; if(c[0]!==8) throw "order"; return 4 }});
        if(mv(m,[2,3],c).join()!=="8,18" || calls!==1) throw "getter";
        const v=[2,3];
        if(mv(a,v,v).join()!=="8,36") throw "alias";
        const out=[];
        Object.setPrototypeOf(out,{__proto__:Array.prototype,set 0(x){calls+=x}});
        mv(a,[2,3],out);
        if(calls!==9 || out[1]!==18 || Object.hasOwn(out,0)) throw "setter";
        """)
    #expect(result.kind == "return")
}

@Test func registerDotProductsRespectOverridesAndReentry() throws {
    let result = try JavaScriptRealm().evaluate("""
        "use strict";
        function run(m,v,C) {
            const a=new C();
            let i=0;
            for(;i<3;i++) a[i]=m[i][0]*v[0]+m[i][1]*v[1];
            return a;
        }
        const m=[[1,2],[2,3],[3,4]], v=[2,3];
        for(let i=0;i<90;i++) if(run(m,v,Array).join()!=="8,13,18") throw "dot";
        let calls=0;
        function Other() { ++calls; this.marker=true; }
        let a=run(m,v,Other);
        if(calls!==1 || a[1]!==13 || !a.marker) throw "constructor";
        const z={valueOf(){++calls;return 5}};
        m[1][0]=z;
        if(run(m,v,Array)[1]!==19 || calls!==2) throw "bailout";
        function round(x) { return Math.round(x); }
        for(let i=0;i<100;i++) if(!Object.is(round(-0.5),-0) || round(-1.5)!==-1 || round(0.5)!==1) throw "round";
        Math.round=function(x){++calls;return 8;};
        if(round(1)!==8 || calls!==3) throw "override";
        """)
    #expect(result.kind == "return")
}

@Test func constructorArrayGuardsAndOverwrites() throws {
    let result = try JavaScriptRealm().evaluate("""
        function Point(a,a,c) { this.p=[a,c,1]; this.next=[a]; }
        function Redefine(a) { this.p=[a]; this.p=7; this.q=[a]; this.q=[a,2]; }
        const first=new Point(1,2), second=new Point(3,4,5);
        if(first.p===second.p || first.p===first.next || first.p[0]!==2 ||
           first.p[1]!==undefined || second.p[1]!==5) throw "parameters";
        const r=new Redefine(11);
        if(r.p!==7 || r.q.join()!=="11,2") throw "overwrite";
        let log=[];
        Object.defineProperty(Point.prototype,"p",{set(v){log.push(v[0]); this.field=v}});
        const last=new Point(0,7,8);
        if(log.join()!=="7" || last.field.join()!=="7,8,1" || Object.hasOwn(last,"p")) throw "inherited";
        function Simple(x) { "use strict"; this.x=[x]; }
        const a=new Simple(1), b=new Simple(1);
        if(a.x===b.x || a.x[0]!==1) throw "alias";
        """)
    #expect(result.kind == "return")
}

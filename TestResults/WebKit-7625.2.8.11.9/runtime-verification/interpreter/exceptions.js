function uleb(n) { let out=[]; do {let b=n%128;n=Math.floor(n/128);out.push(b+(n?128:0))}while(n);return out }
const vec = xs=>[...uleb(xs.length),...xs.flat()];
const str = s=>vec(Array.from(s,c=>c.charCodeAt(0)));
const sec = (i,d)=>[i,...uleb(d.length),...d];
const bin = (...s)=>new Uint8Array([0,97,115,109,1,0,0,0,...s.flat()]);
const type = (p,r)=>[96,...vec(p),...vec(r)];
const exp = (name,t,i)=>[...str(name),t,...uleb(i)];
function body(code,locals=[]) {let b=[...vec(locals),...code,11];return [...uleb(b.length),...b]}
const W=WebAssembly,I=127,L=126,F=125,D=124;
function fn(p,r,code){let m=bin(sec(1,vec([type(p,r)])),sec(3,vec([0])),sec(7,vec([exp("f",0,0)])),sec(10,vec([body(code)])));return new W.Instance(new W.Module(m)).exports.f}
function check(name,work){try{let v=work();print(name,typeof v==="bigint"?v.toString()+"n":JSON.stringify(v))}catch(e){print(name,"THREW "+e.name)}}
function err(work){try{work();return "no error"}catch(e){return e.name}}
const sigs=sec(1,vec([type([I],[]),type([I],[I]),type([],[I])]));
function program(code,imports=[],fnType=1,extra=[]) {
 let m=bin(sigs,...(imports.length?[sec(2,vec(imports))]:[]),sec(3,vec([fnType])),sec(13,vec([[0,0]])),
           sec(7,vec([exp("run",0,imports.filter(x=>x[x.length-2]===0).length),exp("t",4,0)])),sec(10,vec([body(code)])));
 let g={env:{raise:x=>{throw x}}};
 return new W.Instance(new W.Module(m),g).exports
}
check("throw-tag",()=>{let x=program([32,0,8,0]);try{x.run(123)}catch(e){return [e instanceof W.Exception,e.is(x.t),e.getArg(x.t,0)]}});
check("catch-tag",()=>program([6,I,32,0,8,0,7,0,65,1,106,11]).run(41));
check("catch-all",()=>program([6,I,32,0,8,0,25,65,9,11]).run(41));
check("rethrow",()=>program([6,I,6,I,32,0,8,0,7,0,9,0,11,7,0,11]).run(41));
check("delegate",()=>program([6,I,6,I,32,0,8,0,24,0,7,0,11]).run(56));
check("try-table",()=>program([2,I,31,64,1,0,0,0,32,0,8,0,11,65,0,11]).run(88));
check("try-ref",()=>{let x=program([2,105,31,64,1,3,0,32,0,8,0,11,208,105,11,10]);try{x.run(17)}catch(e){return [e.is(x.t),e.getArg(x.t,0)]}});
check("host-exception",()=>program([6,I,32,0,16,0,25,65,7,11],[[...str("env"),...str("raise"),0,1]]).run(22));
check("uncatchable-trap",()=>err(()=>program([6,I,0,25,65,9,11]).run(0)));
check("tag-export",()=>{let m=new W.Module(bin(sigs,sec(13,vec([[0,0]])),sec(7,vec([exp("t",4,0)]))));return [W.Module.exports(m),new W.Instance(m).exports.t.type()]});
check("tag-import",()=>{let m=new W.Module(bin(sigs,sec(2,vec([[...str("env"),...str("tag"),4,0,0]])),sec(7,vec([exp("out",4,0)]))));let t=new W.Tag({parameters:["i32"]});return [W.Module.imports(m),new W.Instance(m,{env:{tag:t}}).exports.out===t]});

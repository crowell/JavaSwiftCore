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
check("empty",()=>[W.validate(bin()),W.validate(new Uint8Array()),W.validate(bin(sec(1,[1,255]))),err(()=>W.Module(bin())),err(()=>new W.Instance({})),err(()=>new W.Module([]))]);
for(const [n,op,a,b,t] of [["i32add",106,2147483647,1,I],["i64mul",126,123456789n,-321n,L],["i32div",109,-2147483648,-1,I],["i64rem",129,-9223372036854775808n,-1n,L],["i32rot",119,0x12345678,16,I],["f32div",149,3.25,2,F],["f64min",164,-0,0,D]])check(n,()=>fn([t,t],[t],[32,0,32,1,op])(a,b));
check("js-types",()=>[fn([I],[I],[32,0])(true),fn([L],[L],[32,0])("123").toString(),err(()=>fn([L],[L],[32,0])(5))]);
check("if",()=>{let f=fn([I],[I],[32,0,4,I,65,7,5,65,9,11]);return [f(0),f(1)]});
check("multi",()=>fn([],[I,D],[65,11,68,0,0,0,0,0,0,248,63])());
check("table/global",()=>{let t=new W.Table({initial:1,maximum:4,element:"externref"});let o={},g=new W.Global({value:"externref",mutable:true},o);t.set(0,g.value);g.value="reset";return [g.type(),g.value,t.get(0)===o,t.grow(2,o),t.length,t.get(2)===o,t.type()]});
for(let shared of [false,true])check("memory"+shared,()=>{let m=new W.Memory({initial:1,maximum:4,shared}),a=m.buffer;new Uint8Array(a)[5]=77;let old=m.grow(1),b=m.buffer,flex=m.toResizableBuffer();let v=[new Uint8Array(flex)[5],m.grow(1),m.buffer===flex,m.toFixedLengthBuffer()===m.buffer];return [old,a===b,a.byteLength,b.byteLength,m.buffer.byteLength,...v,err(()=>m.grow(2)),m.type()]});
check("module",()=>{let m=new W.Module(bin(sec(0,[...str("note"),7,8]),sec(1,vec([type([I],[I])])),sec(2,vec([[...str("env"),...str("inc"),0,0]])),sec(3,vec([0])),sec(5,vec([[1,1,2]])),sec(6,vec([[I,1,65,12,11]])),sec(7,vec([exp("f",0,1),exp("m",2,0),exp("g",3,0)])),sec(10,vec([body([32,0,16,0,35,0,106])])),sec(11,vec([[0,65,3,11,2,72,73]]))));let x=new W.Instance(m,{env:{inc:n=>n+1}}).exports;return [W.Module.imports(m),W.Module.exports(m),Array.from(new Uint8Array(W.Module.customSections(m,"note")[0])),Object.getPrototypeOf(x)===null,Object.isFrozen(x),x.f(12),x.g.value,Array.from(new Uint8Array(x.m.buffer,3,2))]});
check("tag",()=>{let t=new W.Tag({parameters:["i32","externref"]}),o={},e=new W.Exception(t,[7,o]);return [e.is(t),e.is(W.JSTag),e.getArg(t,0),e.getArg(t,1)===o,t.type(),W.JSTag.type(),err(()=>e.getArg(t,2))]});
check("tail",()=>{let f=fn([I],[I],[32,0,4,I,32,0,65,1,107,18,0,5,65,42,11]);return f(40000)});
check("bounds",()=>{let m=bin(sec(1,vec([type([I],[I])])),sec(3,vec([0])),sec(5,vec([[0,1]])),sec(7,vec([exp("load",0,0)])),sec(10,vec([body([32,0,40,2,0])])));let f=new W.Instance(new W.Module(m)).exports.load;return [f(0),err(()=>f(65535)),err(()=>f(-1))]});
check("validation",()=>[bin(sec(1,vec([type([],[I])])),sec(3,vec([0])),sec(10,vec([body([])]))),bin(sec(8,[5])),bin(sec(0,[4,255,255,255,255])),bin(sec(1,[0]),sec(1,[0]))].map(bytes=>W.validate(bytes)));
W.instantiate(bin()).then(x=>print("instantiate-promise",x.module instanceof W.Module,x.instance instanceof W.Instance));
W.compile(bin()).then(x=>print("compile-promise",x instanceof W.Module));
W.compile(new Uint8Array()).catch(e=>print("compile-error",e.name,e instanceof W.CompileError));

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

let items=[["fn",0,[0],fn([],[],[])],["mem",2,[0,1],new W.Memory({initial:1})],["tab",1,[112,0,1],new W.Table({initial:1,element:"funcref"})],["g",3,[127,1],new W.Global({value:"i32",mutable:true},3)],["tag",4,[0,0],new W.Tag({parameters:[]})]];
for(let [n,k,desc,v] of items)check(n,()=>{let m=new W.Module(bin(sec(1,vec([type([],[])])),sec(2,vec([[...str("env"),...str("a"),k,...desc]])),sec(7,vec([exp("x",k,0),exp("y",k,0)]))));let a=new W.Instance(m,{env:{a:v}}).exports,b=new W.Instance(m,{env:{a:v}}).exports;return [a.x===v,a.x===a.y,a.x===b.x,k===4?new W.Exception(a.x,[]).is(v):null,k===4?new W.Exception(v,[]).is(a.x):null]});

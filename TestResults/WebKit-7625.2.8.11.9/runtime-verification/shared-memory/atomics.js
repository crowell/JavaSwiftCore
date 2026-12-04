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

const operations=[["memory.atomic.notify", 0, 4, [127, 127], [127]], ["memory.atomic.wait32", 1, 4, [127, 127, 126], [127]], ["memory.atomic.wait64", 2, 8, [127, 126, 126], [127]], ["atomic.fence", 3, 4, [], []], ["i32.atomic.load", 16, 4, [127], [127]], ["i64.atomic.load", 17, 8, [127], [126]], ["i32.atomic.load8_u", 18, 1, [127], [127]], ["i32.atomic.load16_u", 19, 2, [127], [127]], ["i64.atomic.load8_u", 20, 1, [127], [126]], ["i64.atomic.load16_u", 21, 2, [127], [126]], ["i64.atomic.load32_u", 22, 4, [127], [126]], ["i32.atomic.store", 23, 4, [127, 127], []], ["i64.atomic.store", 24, 8, [127, 126], []], ["i32.atomic.store8_u", 25, 1, [127, 127], []], ["i32.atomic.store16_u", 26, 2, [127, 127], []], ["i64.atomic.store8_u", 27, 1, [127, 126], []], ["i64.atomic.store16_u", 28, 2, [127, 126], []], ["i64.atomic.store32_u", 29, 4, [127, 126], []], ["i32.atomic.rmw.add", 30, 4, [127, 127], [127]], ["i64.atomic.rmw.add", 31, 8, [127, 126], [126]], ["i32.atomic.rmw8.add_u", 32, 1, [127, 127], [127]], ["i32.atomic.rmw16.add_u", 33, 2, [127, 127], [127]], ["i64.atomic.rmw8.add_u", 34, 1, [127, 126], [126]], ["i64.atomic.rmw16.add_u", 35, 2, [127, 126], [126]], ["i64.atomic.rmw32.add_u", 36, 4, [127, 126], [126]], ["i32.atomic.rmw.sub", 37, 4, [127, 127], [127]], ["i64.atomic.rmw.sub", 38, 8, [127, 126], [126]], ["i32.atomic.rmw8.sub_u", 39, 1, [127, 127], [127]], ["i32.atomic.rmw16.sub_u", 40, 2, [127, 127], [127]], ["i64.atomic.rmw8.sub_u", 41, 1, [127, 126], [126]], ["i64.atomic.rmw16.sub_u", 42, 2, [127, 126], [126]], ["i64.atomic.rmw32.sub_u", 43, 4, [127, 126], [126]], ["i32.atomic.rmw.and", 44, 4, [127, 127], [127]], ["i64.atomic.rmw.and", 45, 8, [127, 126], [126]], ["i32.atomic.rmw8.and_u", 46, 1, [127, 127], [127]], ["i32.atomic.rmw16.and_u", 47, 2, [127, 127], [127]], ["i64.atomic.rmw8.and_u", 48, 1, [127, 126], [126]], ["i64.atomic.rmw16.and_u", 49, 2, [127, 126], [126]], ["i64.atomic.rmw32.and_u", 50, 4, [127, 126], [126]], ["i32.atomic.rmw.or", 51, 4, [127, 127], [127]], ["i64.atomic.rmw.or", 52, 8, [127, 126], [126]], ["i32.atomic.rmw8.or_u", 53, 1, [127, 127], [127]], ["i32.atomic.rmw16.or_u", 54, 2, [127, 127], [127]], ["i64.atomic.rmw8.or_u", 55, 1, [127, 126], [126]], ["i64.atomic.rmw16.or_u", 56, 2, [127, 126], [126]], ["i64.atomic.rmw32.or_u", 57, 4, [127, 126], [126]], ["i32.atomic.rmw.xor", 58, 4, [127, 127], [127]], ["i64.atomic.rmw.xor", 59, 8, [127, 126], [126]], ["i32.atomic.rmw8.xor_u", 60, 1, [127, 127], [127]], ["i32.atomic.rmw16.xor_u", 61, 2, [127, 127], [127]], ["i64.atomic.rmw8.xor_u", 62, 1, [127, 126], [126]], ["i64.atomic.rmw16.xor_u", 63, 2, [127, 126], [126]], ["i64.atomic.rmw32.xor_u", 64, 4, [127, 126], [126]], ["i32.atomic.rmw.xchg", 65, 4, [127, 127], [127]], ["i64.atomic.rmw.xchg", 66, 8, [127, 126], [126]], ["i32.atomic.rmw8.xchg_u", 67, 1, [127, 127], [127]], ["i32.atomic.rmw16.xchg_u", 68, 2, [127, 127], [127]], ["i64.atomic.rmw8.xchg_u", 69, 1, [127, 126], [126]], ["i64.atomic.rmw16.xchg_u", 70, 2, [127, 126], [126]], ["i64.atomic.rmw32.xchg_u", 71, 4, [127, 126], [126]], ["i32.atomic.rmw.cmpxchg", 72, 4, [127, 127, 127], [127]], ["i64.atomic.rmw.cmpxchg", 73, 8, [127, 126, 126], [126]], ["i32.atomic.rmw8.cmpxchg_u", 74, 1, [127, 127, 127], [127]], ["i32.atomic.rmw16.cmpxchg_u", 75, 2, [127, 127, 127], [127]], ["i64.atomic.rmw8.cmpxchg_u", 76, 1, [127, 126, 126], [126]], ["i64.atomic.rmw16.cmpxchg_u", 77, 2, [127, 126, 126], [126]], ["i64.atomic.rmw32.cmpxchg_u", 78, 4, [127, 126, 126], [126]]];
for(let [name,sub,width,types,results] of operations){
 for(let shared of [false,true]) {
  const arg=(i)=>types[i]===126?7n:7;
  const moduleBytes=(align)=>bin(sec(1,vec([type(types,results)])),sec(3,vec([0])),
   sec(5,vec([shared?[3,1,3]:[1,1,3]])),sec(7,vec([exp("f",0,0),exp("m",2,0)])),
   sec(10,vec([body([...types.flatMap((_,i)=>[32,i]),254,...uleb(sub),...(sub===3?[0]:[align,0])])])));
  let bytes=moduleBytes(Math.log2(width));try {
   let x=new W.Instance(new W.Module(bytes)).exports,a=new Uint8Array(x.m.buffer);
   let initial=[11,12,13,14,15,16,17,18];a.set(initial,8);
   const invoke=(first,second)=>{
    let args=types.map((t,i)=>i===0?first:arg(i));
    if(sub===1||sub===2){args[1]=sub===2?BigInt(second):second;args[2]=0n}
    if(sub===0)args[1]=2;
    try{return String(x.f(...args))}catch(e){return e.name+":"+e.message.split(" (evaluating")[0]}
   };
   let ok=invoke(8,0),after=Array.from(a.slice(8,16)).join("."),unaligned=width>1&&sub!==3?invoke(9,0):"-";
   let wrongAlign=sub===3?"-":W.validate(moduleBytes(Math.log2(width)+1));
   print(name,shared,ok,after,unaligned,wrongAlign);
  }catch(e){print(name,shared,"ERROR",e.name,e.message.split(" (evaluating")[0])}
 }
}

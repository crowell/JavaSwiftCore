function u(n){let a=[];do{let b=n%128;n=Math.floor(n/128);a.push(n?128+b:b)}while(n);return a}
function sec(n,b){return [n,...u(b.length),...b]}
function mod(...s){return new Uint8Array([0,97,115,109,1,0,0,0,...s.flat()])}
const end=11;
function glob(type,expr,mut=0){return [type,mut,...expr,end]}
const out=sec(7,[1,1,103,3,0]);
function check(k,bytes,run){let valid=WebAssembly.validate(bytes);try{const m=new WebAssembly.Module(bytes);print(k,valid,run(m))}catch(e){print(k,valid,e.name)}}
for(const [ty,op,lit] of [[127,106,65],[126,124,66]]){
 for(let i=0;i<3;i++)for(const x of [0,1,17,63])for(const y of [0,4,24]){
  const expr=[lit,x,lit,y,op+i,lit,7,op+2,lit,9,op+1];
  check([ty,i,x,y].join('-'),mod(sec(6,[1,...glob(ty,expr)]),out),m=>new WebAssembly.Instance(m).exports.g.value);
 }
}
for(const [name,globals] of [
 ['previous',[...glob(127,[65,23]),...glob(127,[35,0,65,3,108])]],
 ['mutable',[...glob(127,[65,23],1),...glob(127,[35,0])]],
 ['forward',[...glob(127,[35,1]),...glob(127,[65,23])]],
 ['self',[...glob(127,[35,0]),...glob(127,[65,23])]],
 ['mismatch',[...glob(126,[66,23]),...glob(127,[35,0])]],
])check(name,mod(sec(6,[2,...globals]),sec(7,[1,1,103,3,1])),m=>new WebAssembly.Instance(m).exports.g.value);
for(const [n,expr] of [['empty',[]],['leftover',[65,0,65,1]],['underflow',[65,1,106]],['mixed',[65,1,66,2,106]],['illegal',[65,1,65,2,109]]])
 check(n,mod(sec(6,[1,...glob(127,expr)]),out),()=>0);
let t=sec(1,[1,96,0,1,127]),f=sec(3,[1,0]),code=sec(10,[1,4,0,65,42,11]);
let decl=sec(9,[1,3,0,1,0]), exp=sec(7,[1,1,116,1,0]);
for(const [n,type,e] of [['fn',112,[210,0]],['null',112,[208,112]],['wrong',111,[210,0]],['badfn',112,[210,3]],['prefix',112,[208,112]]]){
 const table=sec(4,[1,64,n==='prefix'?1:0,type,0,3,...e,11]);check(n,mod(t,f,table,exp,decl,code),m=>{const tb=new WebAssembly.Instance(m).exports.t;return [tb.length,tb.get(1)===tb.get(2),tb.get(1)?.()].join()});
}
let mem=sec(5,[1,0,1]),g=sec(6,[1,...glob(127,[65,5])]),mx=sec(7,[1,1,109,2,0]);
check('data offset',mod(mem,g,mx,sec(11,[1,0,35,0,65,2,108,11,1,42])),m=>new Uint8Array(new WebAssembly.Instance(m).exports.m.buffer)[10]);

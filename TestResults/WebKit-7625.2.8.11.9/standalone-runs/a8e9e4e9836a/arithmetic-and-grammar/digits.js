function show(k,v){let t=v.toString();print(k,t.length,t.slice(0,13),t.slice(-13))}
for (const n of [0n,1n,-1n,0xffffffffffffffffn,0x01010000abcdefn,(-2n)**127n+69n,2n**648n-2n]) {
 for(let r=2;r<=36;r++){
  const val=n.toString(r),p=n<0n?-n:n;
  const ds=p.toString(r);let x=0n;for(const c of ds)x=x*BigInt(r)+BigInt(parseInt(c,36));
  if(x!==p)throw 'round trip '+r;show(r,val);
 }
}
for(const [prefix,digit] of [['0b','101011011'],['0o','562027431'],['0x','de02a9b41'],['','123456789']]){
 const s=digit.repeat(3700),v=BigInt(prefix+s);let radix=prefix==='0b'?2:prefix==='0o'?8:prefix==='0x'?16:10;
 print(prefix||10,v.toString(radix)===s,v.toString(32).slice(-15),v%1234567n+'');
}
function observe(k,f){try{let v=f();print(k,typeof v,typeof v==='bigint'?v.toString(16).slice(-9):v)}catch(e){print(k,e.name,e.message.slice(0,120))}}
for(const v of ['0b','-0x12','0o67 ','  -0023 ','0xyz','0b021','0xfffG','0x0000','00','+','2\u200b'])observe(v,()=>BigInt(v));
const hi=(1n<<1048400n)+23n;
for(const [k,f] of [['add',()=>hi+19n],['sub',()=>hi-hi],['mul',()=>hi*5n],['large mul',()=>hi*hi],['inN',()=>BigInt.asIntN(1048402,hi)],['intString',()=>hi.toString(16).length]])observe(k,f);

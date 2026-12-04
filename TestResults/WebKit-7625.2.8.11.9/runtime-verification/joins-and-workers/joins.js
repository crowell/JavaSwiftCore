function describe(s){return [s.length,s.slice(0,13),s.slice(-13),s.charCodeAt(Math.floor(s.length/2))].join('/')}
function test(name,fn){try{print(name,describe(fn()))}catch(e){print(name,e.name,e.message)}}
for (const l of [0,7,4095,4096,1090000,3050001]) {
 let a=Array(l);if(l>6){a[0]='xyz';a[3]=27;a[l-1]='last'}
 for(const sep of ['',':','-|'])test('holes '+l+' '+sep,()=>a.join(sep));
}
let a=Array(5000),proto=Object.create(Array.prototype);
Object.defineProperty(proto,100,{get(){a[4999]='late';return 'getter'}});
Object.setPrototypeOf(a,proto);
test('inherited',()=>a.join(''));
let b=Array(5000);b[0]={toString(){b[3000]='new';return 'first'}};
test('element-coercion',()=>b.join(''));
let c=Array(5000);Object.defineProperty(c,8,{get(){c[90]='!';return 'called'}});
test('own-getter',()=>c.join(''));
test('oversize',()=>Array(4096).join('x'.repeat(600000)));
for(const T of [Uint8Array,Int16Array,Float32Array,BigInt64Array]){
 let buf=new ArrayBuffer(34*1024*1024),v=new T(buf,T.BYTES_PER_ELEMENT,1123456);
 v[2]=T===BigInt64Array?42n:42;v[v.length-2]=T===BigInt64Array?-6n:-6;
 for(const sep of ['',':'])test(T.name+sep,()=>v.join(sep));
}
let r=new ArrayBuffer(12,{maxByteLength:40}),v=new Uint8Array(r);v.set([1,2,3,4,5,6]);
test('resize during coercion',()=>v.join({toString(){r.resize(3);return '!'}}));
test('locale scalar',()=>[5,{toLocaleString(){return '+'.repeat(1080000)}}].toLocaleString());

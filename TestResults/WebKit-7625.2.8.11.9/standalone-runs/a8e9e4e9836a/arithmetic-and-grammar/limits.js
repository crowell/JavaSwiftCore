function test(n,f){try{let v=f();print(n,typeof v,typeof v==='bigint'?String(v&65535n):v)}catch(e){print(n,e.name,e.message.slice(0,140))}}
for(const k of [131071,131072,160003,1048511,1048512,1048574,1048575,1048576,1048577]){
 test('shift '+k,()=>1n<<BigInt(k));
 test('power '+k,()=>2n**BigInt(k));
 test('negpower '+k,()=>(-2n)**BigInt(k));
 test('string '+k,()=>BigInt('0b1'+'0'.repeat(k)));
 test('asUint '+k,()=>BigInt.asUintN(k,-1n));
 test('asInt '+k,()=>BigInt.asIntN(k,-1n));
}
for(const base of [-1n,0n,1n,2n])test('large exponent '+base,()=>base**(1n<<70n));
for(const v of [0n,1n,-1n])for(const s of [1n<<80n,-(1n<<80n)]){
 test('big shift '+v+' '+s,()=>v<<s);
 test('big shiftR '+v+' '+s,()=>v>>s);
}

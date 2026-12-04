function answer(s){let hash=3;for(let i=0;i<s.length;i+=Math.max(1,Math.floor(s.length/321)))hash=(hash*31+s.charCodeAt(i))>>>0;return [s.length,s.slice(0,9),s.slice(-9),hash].join('/')}
for(const size of [0,1,2,3,4,4089,4095,4096,4097,32769,1092345]){
 for(const offset of [0,1,2,5]){
  const buffer=new ArrayBuffer(35*1024*1024),v=new Uint8Array(buffer,offset,size);
  for(const i of [0,1,2,9,4089,4094,4095,4096,8194,size-2,size-1])if(i>=0&&i<size)v[i]=(i+189)&255;
  for(const method of ['toHex','toBase64'])for(const opts of method==='toHex'?[{}]:[{},{alphabet:'base64url'},{omitPadding:true}])
   print(size,offset,method,answer(v[method](opts)));
 }
}

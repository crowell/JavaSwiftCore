const unit=String.fromCharCode(0xd800,99);
for(let n of [2047,2048,2049,16385,17*1024*1024]) {
 let s=unit.repeat(n),t="Z".padStart(s.length+2,unit),u="Z".padEnd(s.length+2,unit);
 function codes(x){return Array.from({length:x.length},(_,i)=>x.charCodeAt(i)).join(",")}
 print(n,"lengths",s.length,t.length,u.length);
 print(n,"ends",codes(s.slice(-5)),codes(t.slice(-5)),codes(u.slice(0,5)));
 print(n,"middle",s.charCodeAt(n),s.charCodeAt(n-1),s.charCodeAt(n+1));
 print(n,"concat",("a"+s).length,s.concat("z").at(-1));
 print(n,"comparison",(s+"x")<(s+"y"),s===s.slice(0,n)+s.slice(n),("a"+s)>s);
 let key = s.slice(0,n)+s.slice(n);
 let m=new Map([[key,11]]);print(n,"map",m.has(s), m.get(s));
}
for(let op of [()=>unit.repeat(2**30),()=>"x".padEnd(2**32)]) {
 try{print(op().length)}catch(e){print(e.name,e.message.split(" (evaluating")[0])}
}

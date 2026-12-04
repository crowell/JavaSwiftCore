for(let n of [4095,4096,4097,16000,32767,32768,32769,40000]) {
 let s="()".repeat(n);try{let r=new RegExp(s);print(n,"parsed",r.exec("").length)}catch(e){print(n,e.name,e.message.split(" (evaluating")[0])}
}
for(let a of ["2147483647","2147483648","4294967294","4294967295","4294967296","18446744073709551614","18446744073709551615","18446744073709551616"]){
 for(let s of ["(?:x){"+a+"}","x{0,"+a+"}","x{"+a+"}y"]){
   try{let r=new RegExp(s);try{print(s,"result",r.test("xx"))}catch(e){print(s,"match",e.name,e.message.split(" (evaluating")[0])}}catch(e){print(s,"compile",e.name,e.message.split(" (evaluating")[0])}
 }
}

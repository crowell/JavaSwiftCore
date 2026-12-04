function observe(re,text,limit) {
  /seed(s)/.test("hello seeds"); re.lastIndex=2;
  const result = re[Symbol.split](text,limit);
  print(JSON.stringify([result,re.lastIndex,RegExp.input,RegExp.lastMatch,RegExp.leftContext,RegExp.rightContext,RegExp.$1]));
}
for (const re of [/$/,/$/y,/(?:)/u,/(?:)/uy,/(b)|(x)/,/(?=abc)/,/(^$)/,/z/])
 for (const text of ["abc","🪐a",""]) for (const limit of [undefined,0,1,3]) observe(re,text,limit);
const r=/a/;
observe(r,"abc",{valueOf(){r.compile("b");return 4}});
let hits=0;
class Custom extends RegExp { exec(s){++hits;return super.exec(s)} }
observe(new Custom("a"),"baac",4);print(hits);
let calls=0;
Object.defineProperty(RegExp,Symbol.species,{configurable:true,get(){++calls;return RegExp}});
observe(/$/,"abc");print(calls);

from pathlib import Path
p=Path(__file__).resolve().parent;fixtures=p/'fixtures';fixtures.mkdir(exist_ok=True)
for kind in ['cycle','chain','alias']:
 n=256
 d=fixtures/kind;d.mkdir(exist_ok=True)
 for i in range(n):
  body='export let answer = 42; export default 11;' if i==n-1 else ('export {answer} from ' if kind=='alias' else 'export * from ')+f'"./{i+1}.mjs";'
  if kind=='cycle' and i==n-1:body+='import "./0.mjs";'
  if i%31==0:body+='await Promise.resolve();'
  (d/f'{i}.mjs').write_text(body+f'trace.push({i});')
 (d/'test.mjs').write_text('globalThis.trace=[]; const ns = await import("./0.mjs"); print(Object.keys(ns), ns.answer, trace.length, trace[0], trace[trace.length-1], trace.every((n,i)=>n===255-i));')
base=Path('.build/upstream-jsc/WebKit/JSTests/stress')
for n in ['modules-syntax-error','modules-syntax-error-with-names']:
 s=(base/(n+'.js')).read_text();a=s.index('function checkModuleSyntaxError(');z=s.index('\n}',a)+2
 s=s[:a]+'''function checkModuleSyntaxError(source, expected) {
   let observed = 'accepted'; try { checkModuleSyntax(source) } catch (e) { observed = String(e); }
   print(JSON.stringify({source,expected,observed}));
}'''+s[z:];(fixtures/(n+'.js')).write_text(s)
q=p.parent/'function-refs';s=(q/'cases.js').read_text().split('for(let n of [99,100])')[0]
s+='''
const otherSig = sig([],[]), f1 = [add,{type:1,body:[]}], foreign=new WebAssembly.Instance(new WebAssembly.Module(mod([plain,otherSig],f1))).exports;
for (const nullable of [false,true]) for (const op of [20,21,22,23]) for (const target of [0,1,112,0x73]) {
    const cast = op>=22;
    let bytes=mod([plain,otherSig,sig([[nullable?99:100,112]],cast?[112]:[I])],[{type:2,body:[32,0,251,op,target]}]);
    for (const [key,value] of Object.entries({first:foreign.f0,second:foreign.f1,none:null}))
        check('ref '+[nullable,op,target,key],bytes,x=>x.f0(value));
}
for(const code of [20,21,22,23])for(const type of [N,E,0,1]) {
 check('validate ref '+[code,type],mod([plain,sig([E],code<22?[I]:[E])],[{type:1,body:[32,0,251,code,type]}]));
}
'''
(fixtures/'casts.js').write_text(s)

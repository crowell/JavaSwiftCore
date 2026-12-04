const sources=[
 'for(var x,y of []){}','for(x=3 of []){}','for(var x=3 of []){}','for(let x=3 in []){}','for(let x,y in []){}',
 'for({} of []){}','for(f() of []){}','for(x?.y in []){}','for(void 0 of []){}','for((x=3) of []){}',
 'function f({+}){}','function f(,){}','class A{get\n*x(){}}','({get\n*x(){}})','function f(1){}','try {}catch(42){}',
'try{}catch(){}','try{}catch }','try{}catch','try{}catch 3','try{}catch(+){}','try{}catch([]){}','try{}catch(a {}',
'function f(,){}','function f(a,,){}','function f(!){}','function f(...,){}','let f=(a,,)=>0',
'let {,}=o','({,}=o)','const {,a}=o','function f({,}){}','let {42}=o','let {foo,,}=o',
'for(42 of []){}','for(42 in []){}','async function f(){for await(42 of []){}}','function f(){for(new.target of []){}}',
'for(a+b of []){}','for(a,b of []){}','for((a+b) in []){}','for(const a=4 of []){}',
'async function f(){for await(a in []){}}','async function f(){for await(let a; a; a++){}}',
'class A{get *x(){}}','class A{set *x(y){}}','function ** x(){}','({get *g(){}})','let p;for(p of []){}',
'function f(a,){}','function f(a,...rest,){}'
];
for(const s of sources){let result;try{Function(s);result='valid'}catch(e){result=e.name+' '+e.message}print(JSON.stringify([s,result]));}

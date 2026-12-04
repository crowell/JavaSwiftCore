let seed=305419896;
function next(){seed=(Math.imul(seed,1664525)+1013904223)>>>0;return BigInt(seed)}
function integer(n){let v=0n;while(n--)v=(v<<32n)|next();return v}
function check(a,b){let q=a/b,r=a%b;if(q*b+r!==a||(r<0n?-r:r)>=(b<0n?-b:b))throw new Error("division");print(q.toString(16),r.toString(16))}
for(let i=0;i<220;i++) {
 const a=integer(1+i%42),b=integer(1+i%17)||1n;
 for(const sa of [a,-a])for(const sb of [b,-b])check(sa,sb);
}
for(const m of [(1n<<32n)-1n,1n<<32n,(1n<<63n)+17n,(1n<<256n)-1n]){
 for(const d of [-1n,0n,1n])for(const k of [1n,(1n<<32n)-1n,(1n<<62n)+1n])check(m*k+d,m);
}
try{print(1n/0n)}catch(e){print(e.name,e.message)}

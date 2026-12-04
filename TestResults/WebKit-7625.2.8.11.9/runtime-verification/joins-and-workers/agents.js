const memory=new WebAssembly.Memory({initial:2,maximum:20,shared:true}), old=memory.buffer;
const worker=String.raw`$262.agent.receiveBroadcast((x,i)=>{
 if(x instanceof WebAssembly.Memory){let p=x.grow(1); new Uint8Array(x.buffer)[p*65536]=p; $262.agent.report("memory "+p)}
 else if(x instanceof WebAssembly.Module){ $262.agent.report("module "+new WebAssembly.Instance(x).exports.f()); }
 else { $262.agent.report("buffer "+x.byteLength+" "+x.maxByteLength+" "+x.growable); }
 $262.agent.leaving();
});`;
for(let i=0;i<6;i++)$262.agent.start(worker);
$262.agent.broadcast(memory,1);
let reports=[];
for(let i=0;i<6;i++)reports.push(waitForReport());
print(reports.sort().join(),memory.buffer.byteLength,old.byteLength,[2,3,4,5,6,7].map(i=>new Uint8Array(memory.buffer)[i*65536]).join());
const binary=[0,97,115,109,1,0,0,0,1,5,1,96,0,1,127,3,2,1,0,7,5,1,1,102,0,0,10,6,1,4,0,65,42,11];
for(const x of [old,memory.toResizableBuffer(),new WebAssembly.Module(new Uint8Array(binary))]) {
 $262.agent.start(worker); $262.agent.broadcast(x,2); print(waitForReport());
}

$262.agent.start(`let result=$262.agent.receiveBroadcast(function(){ "use strict"; return this===null?"null receiver":"different receiver" }); $262.agent.report(result); $262.agent.leaving()`);
$262.agent.broadcast(memory);print("callback",waitForReport());

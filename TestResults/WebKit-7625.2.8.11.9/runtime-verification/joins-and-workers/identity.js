for(const shared of [false,true])for(const mode of ['initial','resizable','fixed']){
 const m=new WebAssembly.Memory({initial:2,maximum:6,shared});
 const b=mode==='initial'?m.buffer:mode==='fixed'?m.toFixedLengthBuffer():m.toResizableBuffer();
 const old=m.grow(0);print(shared,mode,old,b===m.buffer,b.byteLength,m.buffer.byteLength);
}

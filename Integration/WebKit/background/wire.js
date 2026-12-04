// WebKit StructuredCloneTags, wire format 15. Byte offsets and buffer lengths
// are little-endian uint64 values. Object and string references use the width
// of the corresponding pool at the reference site.
function webKitMessageCodec(portID) {
    const types = [DataView, Int8Array, Uint8Array, Uint8ClampedArray, Int16Array,
        Uint16Array, Int32Array, Uint32Array, Float32Array, Float64Array, BigInt64Array, BigUint64Array];
    const end = 0xffffffff, stringRef = 0xfffffffe, named = 0xfffffffd;
    function fail() { const e = new Error("Invalid structured-clone data or transfer list"); e.name="DataCloneError"; throw e; }
    function width(count) { return count <= 255 ? 1 : count <= 65535 ? 2 : 4; }
    function encode(input, transfer) {
        const ports=[], positions=new Map(), seen=new Set(), objects=new Map(), bytes=[];
        for (const item of transfer) {
            if (seen.has(item)) fail();
            seen.add(item);
            const id=portID(item);
            if (id !== undefined) { positions.set(item,ports.length); ports.push(id); }
            else if (!(item instanceof ArrayBuffer) || item.detached) fail();
        }
        function uint(value, count) {
            for(let i=0;i<count;i++) { bytes.push(value % 256); value=Math.floor(value/256); }
        }
        function double(value) {
            const data=new DataView(new ArrayBuffer(8)); data.setFloat64(0,value,true);
            for(let i=0;i<8;i++) bytes.push(data.getUint8(i));
        }
        function string(s) {
            uint(s.length,4);
            for(let i=0;i<s.length;i++) uint(s.charCodeAt(i),2);
        }
        function prop(k,obj,depth) { string(k); write(obj[k],depth+1); }
        function write(v,depth) {
            if(depth>1024) fail();
            if(v===null) { bytes.push(4); return; }
            if(v===undefined) { bytes.push(3); return; }
            if(typeof v==="string") { bytes.push(v.length?16:17); if(v.length) string(v); return; }
            if(typeof v==="boolean") { bytes.push(v?9:8); return; }
            if(typeof v==="number") { bytes.push(10); double(v); return; }
            if(typeof v==="bigint") {
                bytes.push(47,v<0n?1:0); let n=v<0n?-v:v;
                const digits=[]; while(n) { digits.push(Number(n & 255n)); n=n>>8n; }
                const words=Math.ceil(digits.length/8); uint(words,4);
                for(let i=0;i<words*8;i++) bytes.push(digits[i]||0);
                return;
            }
            if(typeof v!=="object") fail();
            if(objects.has(v)) { bytes.push(19); uint(objects.get(v),width(objects.size)); return; }
            if(portID(v)!==undefined) {
                if(!positions.has(v)) fail();
                bytes.push(20); uint(positions.get(v),4); return;
            }
            if(v instanceof Date) { bytes.push(11); double(v.getTime()); return; }
            if(v instanceof RegExp) { bytes.push(18); string(v.source); string(v.flags); return; }
            if(ArrayBuffer.isView(v)) {
                const ix=types.findIndex(t=>v instanceof t); if(ix<0) fail();
                bytes.push(22,ix); uint(v.byteOffset,8); uint(v.byteLength,8);
                write(v.buffer,depth+1); objects.set(v,objects.size); return;
            }
            objects.set(v,objects.size);
            if(v instanceof ArrayBuffer) {
                if(v.detached) fail();
                bytes.push(21); uint(v.byteLength,8);
                for(const b of new Uint8Array(v)) bytes.push(b);
            } else if(Array.isArray(v)) {
                bytes.push(1); uint(v.length,4);
                const names=[];
                for(const k of Object.keys(v)) {
                    const i=Number(k);
                    if(Number.isInteger(i) && i>=0 && i<v.length && String(i)===k) {
                        uint(i,4); write(v[k],depth+1);
                    } else names.push(k);
                }
                uint(end,4);
                if(names.length) { uint(named,4); for(const k of names) prop(k,v,depth); }
                uint(end,4);
            } else if(v instanceof Map) {
                bytes.push(30); for(const [k,x] of v) { write(k,depth+1); write(x,depth+1); }
                bytes.push(31); uint(end,4);
            } else if(v instanceof Set) {
                bytes.push(29); for(const x of v) write(x,depth+1);
                bytes.push(32); uint(end,4);
            } else {
                if(Object.prototype.toString.call(v)!=="[object Object]") fail();
                bytes.push(2); for(const k of Object.keys(v)) prop(k,v,depth);
                uint(end,4);
            }
        }
        uint(15,4); write(input,0);
        return [bytes,ports];
    }
    function decode(bytes,ports,transfers) {
        let index=0;
        const objects=[], strings=[], buffers=new Map();
        function available(n) { if(!Number.isSafeInteger(n) || n<0 || n>bytes.length-index) fail(); }
        function uint(n) {
            available(n); let num=0, step=1;
            for(let i=0;i<n;i++) { num+=bytes[index++]*step; step*=256; }
            if(!Number.isSafeInteger(num)) fail();
            return num;
        }
        function double() {
            available(8); const v=new DataView(new ArrayBuffer(8));
            for(let i=0;i<8;i++) v.setUint8(i,bytes[index++]);
            return v.getFloat64(0,true);
        }
        function string(size) {
            if(size===stringRef) {
                const i=uint(width(strings.length)); if(i>=strings.length) fail(); return strings[i];
            }
            const latin=size>=0x80000000, n=latin?size-0x80000000:size;
            available(n*(latin?1:2)); let s="";
            for(let i=0;i<n;i++) s+=String.fromCharCode(uint(latin?1:2));
            strings.push(s); return s;
        }
        function set(obj,k,value) { Object.defineProperty(obj,k,{value,writable:true,enumerable:true,configurable:true}); }
        function properties(obj,depth) {
            let size; while((size=uint(4))!==end) set(obj,string(size),read(depth+1));
        }
        function read(depth) {
            if(depth>1024) fail();
            const tag=uint(1);
            switch(tag) {
            case 1: {
                const a=new Array(uint(4)); objects.push(a);
                let i; while((i=uint(4))!==end) { if(i>=a.length) fail(); set(a,i,read(depth+1)); }
                i=uint(4); if(i===named) properties(a,depth); else if(i!==end) fail();
                return a;
            }
            case 2: { const o={}; objects.push(o); properties(o,depth); return o; }
            case 3: return undefined;
            case 4: return null;
            case 5: return uint(4)|0;
            case 6: return 0;
            case 7: return 1;
            case 8: return false;
            case 9: return true;
            case 10: return double();
            case 11: return new Date(double());
            case 16: return string(uint(4));
            case 17: return "";
            case 18: return new RegExp(string(uint(4)),string(uint(4)));
            case 19: { const i=uint(width(objects.length)); if(i>=objects.length) fail(); return objects[i]; }
            case 20: { const i=uint(4); if(i>=ports.length) fail(); return ports[i]; }
            case 21: {
                const n=uint(8); available(n);
                const b=Uint8Array.from(bytes.slice(index,index+n)).buffer; index+=n; objects.push(b); return b;
            }
            case 22: {
                const t=types[uint(1)], offset=uint(8), n=uint(8), buffer=read(depth+1);
                if(!t || !(buffer instanceof ArrayBuffer) || n%(t.BYTES_PER_ELEMENT||1)) fail();
                const v=new t(buffer,offset,n/(t.BYTES_PER_ELEMENT||1)); objects.push(v); return v;
            }
            case 23: {
                const i=uint(4); if(i>=transfers.length) fail();
                if(!buffers.has(i)) buffers.set(i,Uint8Array.from(transfers[i]).buffer);
                return buffers.get(i);
            }
            case 29: case 30: {
                const map=tag===30, o=map?new Map():new Set(); objects.push(o);
                while(bytes[index] !== (map?31:32)) {
                    const k=read(depth+1); if(map) o.set(k,read(depth+1)); else o.add(k);
                }
                index++; properties(o,depth); return o;
            }
            case 47: {
                const sign=uint(1), n=uint(4)*8; available(n);
                let value=0n; for(let i=n-1;i>=0;i--) value=(value<<8n)+BigInt(bytes[index+i]);
                index+=n; return sign?-value:value;
            }
            default: fail();
            }
        }
        if(uint(4)!==15) fail();
        const value=read(0); if(index!==bytes.length) fail();
        return value;
    }
    return {encode,decode};
}

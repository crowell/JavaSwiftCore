// Both sides run this codec locally. WebKit performs the actual structured clone
// between threads. References in a message graph preserve cycles and aliases.
function messageCodec(portID, getPort) {
    const views = { Int8Array, Uint8Array, Uint8ClampedArray, Int16Array, Uint16Array,
        Int32Array, Uint32Array, Float32Array, Float64Array, BigInt64Array, BigUint64Array, DataView };
    function unsupported() { const e = new Error("Unsupported structured-clone value"); e.name = "DataCloneError"; throw e; }
    function encode(value) {
        const nodes = [], seen = new Map();
        function visit(v) {
            if (v === null || typeof v === "string" || typeof v === "boolean") return v;
            if (typeof v === "undefined") return ["undefined"];
            if (typeof v === "bigint") return ["bigint", String(v)];
            if (typeof v === "number") return Number.isFinite(v) && !Object.is(v, -0) ? v : ["number", Object.is(v,-0) ? "-0" : String(v)];
            if (typeof v !== "object") return unsupported();
            if (seen.has(v)) return ["ref", seen.get(v)];
            const i = nodes.length;
            seen.set(v,i); nodes.push(null);
            const port = portID(v);
            let node;
            if (port !== undefined) node = ["port", port];
            else if (v instanceof ArrayBuffer) node = ["buffer", Array.from(new Uint8Array(v))];
            else if (ArrayBuffer.isView(v)) {
                const name = Object.prototype.toString.call(v).slice(8,-1);
                if (!Object.hasOwn(views, name)) return unsupported();
                node = ["view", name, visit(v.buffer), v.byteOffset, name === "DataView" ? v.byteLength : v.length];
            } else if (v instanceof Map) node = ["map", Array.from(v, pair => [visit(pair[0]), visit(pair[1])])];
            else if (v instanceof Set) node = ["set", Array.from(v, visit)];
            else if (v instanceof Date) node = ["date", visit(v.getTime())];
            else if (v instanceof RegExp) node = ["regexp", v.source, v.flags];
            else {
                if (!Array.isArray(v) && Object.prototype.toString.call(v) !== "[object Object]") return unsupported();
                const properties = Object.keys(v).map(key => [key, visit(v[key])]);
                node = Array.isArray(v) ? ["array", v.length, properties] : ["object", properties];
            }
            nodes[i] = node;
            return ["ref", i];
        }
        return [visit(value), nodes];
    }
    function decode(graph) {
        const nodes = graph[1], values = new Map();
        function read(v) {
            if (!Array.isArray(v)) return v;
            if (v[0] === "undefined") return undefined;
            if (v[0] === "number") return Number(v[1]);
            if (v[0] === "bigint") return BigInt(v[1]);
            if (v[0] !== "ref") return unsupported();
            const i = v[1];
            if (values.has(i)) return values.get(i);
            const n = nodes[i];
            let obj;
            switch (n[0]) {
            case "array": obj = new Array(n[1]); break;
            case "object": obj = {}; break;
            case "map": obj = new Map(); break;
            case "set": obj = new Set(); break;
            case "date": obj = new Date(read(n[1])); break;
            case "regexp": obj = new RegExp(n[1], n[2]); break;
            case "port": obj = getPort(n[1]); break;
            case "buffer": obj = Uint8Array.from(n[1]).buffer; break;
            case "view":
                if (!Object.hasOwn(views,n[1])) return unsupported();
                obj = new views[n[1]](read(n[2]), n[3], n[4]); break;
            default: return unsupported();
            }
            values.set(i,obj);
            if (n[0] === "map") for (const [k,x] of n[1]) obj.set(read(k),read(x));
            if (n[0] === "set") for (const x of n[1]) obj.add(read(x));
            if (n[0] === "array" || n[0] === "object") {
                for (const [k,x] of n[n[0] === "array" ? 2 : 1])
                    Object.defineProperty(obj, k, {value: read(x), enumerable: true, configurable: true, writable: true});
            }
            return obj;
        }
        return read(graph[0]);
    }
    return {encode, decode};
}

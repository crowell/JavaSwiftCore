// Executed by the JSC shell. The harness and the tested script use distinct realms.
(function (sourcePath) {
    const jit = jscOptions().useJIT;
    if (jit !== false && jit !== 0) throw new Error("JSC did not disable its JIT");
    const {source, afterJobs} = JSON.parse(readFile(sourcePath));
    const realm = $262.createRealm();
    const plain = realm.global.Object.prototype;
    const arrayPrototype = realm.global.Array.prototype;
    const binaryTypes = ["ArrayBuffer", "SharedArrayBuffer", "DataView", "Int8Array", "Uint8Array",
        "Uint8ClampedArray", "Int16Array", "Uint16Array", "Int32Array", "Uint32Array",
        "Float16Array", "Float32Array", "Float64Array", "BigInt64Array", "BigUint64Array"];
    const brands = new Map(["Date", "Map", "Set", "RegExp", ...binaryTypes].filter(n => realm.global[n]).map(n => [realm.global[n].prototype, n]));
    const taPrototype = Object.getPrototypeOf(Uint8Array.prototype);
    function intrinsicGet(proto, key, obj) {
        return Object.getOwnPropertyDescriptor(proto, key).get.call(obj);
    }
    const errors = new Map();
    const builtins = new Map();
    for (const name of ["Error", "AggregateError", "TypeError", "ReferenceError", "RangeError", "SyntaxError", "URIError", "EvalError"]) {
        const constructor = realm.global[name];
        errors.set(constructor.prototype, name);
        builtins.set(constructor, name);
    }

    // Capture immutable identities before guest code can replace any global property.
    function remember(value, name) {
        if (typeof value === "function" && !builtins.has(value)) builtins.set(value, name);
    }
    for (const name of ["eval", "isNaN", "isFinite", "parseInt", "parseFloat", "encodeURI", "decodeURI", "encodeURIComponent", "decodeURIComponent", "escape", "unescape"]) remember(realm.global[name], name);
    const wellKnown = new Map();
    for (const name of Object.getOwnPropertyNames(Symbol)) {
        if (typeof Symbol[name] === "symbol") wellKnown.set(Symbol[name], name);
    }
    const typedArray = Object.getPrototypeOf(realm.global.Uint8Array);
    for (const name of ["Object", "Function", "Array", "String", "Boolean", "Number", "BigInt", "Symbol", "Reflect",
                        "Math", "JSON", "Atomics", "Date", "Map", "Set", "WeakMap", "WeakSet", "WeakRef", "Iterator", "Proxy", "RegExp", "TypedArray", ...binaryTypes, ...errors.values()]) {
        const target = name === "TypedArray" ? typedArray : realm.global[name];
        if (!target) continue;
        remember(target, name);
        for (const [owner, prefix] of [[target, name], [target.prototype, name + ".prototype"]]) {
            if (!owner) continue;
            for (const key of Reflect.ownKeys(owner)) {
                if (key === "constructor" || key === "prototype") continue;
                const symbol = typeof key === "symbol";
                if (symbol && !wellKnown.has(key)) continue;
                const keyName = symbol ? "[Symbol." + wellKnown.get(key) + "]" : key;
                const descriptor = Object.getOwnPropertyDescriptor(owner, key);
                if ("value" in descriptor) remember(descriptor.value, prefix + "." + keyName);
                else {
                    const qualified = symbol || name === "Map" || name === "Set" || name === "Iterator" || name === "RegExp" || name === "TypedArray" || binaryTypes.includes(name);
                    const lead = qualified ? prefix + "." : "";
                    remember(descriptor.get, lead + "get " + keyName);
                    remember(descriptor.set, lead + "set " + keyName);
                }
            }
        }
    }

    function units(text) {
        const result = [];
        for (let i = 0; i < text.length; ++i) result.push(text.charCodeAt(i));
        return result;
    }

    function snapshot(kind, root) {
        const ids = new Map();
        const symbolIDs = new Map();
        const queue = [];
        const objects = [];
        const bits = new DataView(new ArrayBuffer(8));
        function encode(v) {
            if (v === null) return ["null"];
            switch (typeof v) {
            case "undefined": return ["undefined"];
            case "boolean": return ["boolean", v];
            case "string": return ["string", units(v)];
            case "symbol":
                if (wellKnown.has(v)) return ["symbol", "wellKnown", null, units(wellKnown.get(v))];
                if (Symbol.keyFor(v) !== undefined) return ["symbol", "registered", null, units(Symbol.keyFor(v))];
                if (!symbolIDs.has(v)) symbolIDs.set(v, symbolIDs.size);
                return ["symbol", "local", symbolIDs.get(v), v.description === undefined ? null : units(v.description)];
            case "bigint": return ["bigint", String(v)];
            case "number":
                if (Number.isNaN(v)) return ["number", "NaN"];
                bits.setFloat64(0, v, false);
                return ["number", bits.getUint32(0).toString(16).padStart(8, "0")
                    + bits.getUint32(4).toString(16).padStart(8, "0")];
            case "function":
                if (builtins.has(v)) return ["builtin", builtins.get(v)];
                throw new Error("unsupported function result");
            case "object":
                if (!ids.has(v)) {
                    ids.set(v, queue.length);
                    queue.push(v);
                }
                return ["ref", ids.get(v)];
            default: throw new Error("unsupported result type: " + typeof v);
            }
        }

        const value = encode(root);
        for (const obj of queue) {
            const proto = Object.getPrototypeOf(obj);
            const errorClass = errors.get(proto);
            const brand = brands.get(proto);
            if (!brand && proto !== null && !errorClass && proto !== (Array.isArray(obj) ? arrayPrototype : plain)) {
                throw new Error("unsupported object prototype");
            }
            const properties = [];
            for (const key of Reflect.ownKeys(obj)) {
                // JSC attaches engine diagnostics to Error instances.
                if (errorClass && ["stack", "line", "column", "sourceURL"].includes(key)) continue;
                const descriptor = Object.getOwnPropertyDescriptor(obj, key);
                if (!("value" in descriptor)) {
                    throw new Error("unsupported property descriptor");
                }
                properties.push(typeof key === "symbol"
                    ? {symbolKey: encode(key), value: encode(descriptor.value)}
                    : {key: units(key), value: encode(descriptor.value)});
            }
            const record = {tag: brand || errorClass || (Array.isArray(obj) ? "Array" : proto === null ? "NullPrototype" : "Object"), properties};
            if (brand === "Date") record.dateValue = encode(Date.prototype.getTime.call(obj));
            else if (brand === "Map") record.entries = Array.from(Map.prototype.entries.call(obj), ([k,v]) => [encode(k), encode(v)]);
            else if (brand === "Set") record.entries = Array.from(Set.prototype.values.call(obj), k => [encode(k)]);
            else if (brand === "RegExp") {
                record.source = units(intrinsicGet(RegExp.prototype, "source", obj));
                const keys = ["hasIndices", "global", "ignoreCase", "multiline", "dotAll", "unicode", "unicodeSets", "sticky"];
                record.flags = units(keys.map((k,i) => intrinsicGet(RegExp.prototype, k, obj) ? "dgimsuvy"[i] : "").join(""));
            } else if (brand === "ArrayBuffer" || brand === "SharedArrayBuffer") {
                const shared = brand === "SharedArrayBuffer";
                const p = shared ? SharedArrayBuffer.prototype : ArrayBuffer.prototype;
                record.detached = !shared && intrinsicGet(p, "detached", obj);
                record.bytes = record.detached ? [] : Array.from(new Uint8Array(obj));
                if (intrinsicGet(p, shared ? "growable" : "resizable", obj)) record.maximum = intrinsicGet(p, "maxByteLength", obj);
            } else if (brand) {
                const p = brand === "DataView" ? DataView.prototype : taPrototype;
                record.buffer = encode(intrinsicGet(p, "buffer", obj));
                try {
                    record.byteOffset = intrinsicGet(p, "byteOffset", obj);
                    record.byteLength = intrinsicGet(p, "byteLength", obj);
                } catch (e) { if (!(e instanceof TypeError)) throw e; }
            }
            objects.push(record);
        }
        const result = {kind, value, objects};
        if (kind === "error") result.name = errors.get(Object.getPrototypeOf(root));
        return result;
    }

    let value;
    let kind = "return";
    try {
        value = realm.evalScript(source);
        if (afterJobs !== null) {
            drainMicrotasks();
            value = realm.evalScript(afterJobs);
        }
    } catch (thrown) {
        value = thrown;
        kind = thrown !== null && typeof thrown === "object" && errors.has(Object.getPrototypeOf(thrown))
            ? "error" : "throw";
    }
    // A failure to serialize the result is a harness error, never a guest exception.
    print(JSON.stringify(snapshot(kind, value)));
})(arguments[0]);

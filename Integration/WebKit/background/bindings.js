// These bindings and all page-supplied callbacks execute in the Swift realm.
const root = globalThis, wrappers = new Map(), portIds = new WeakMap();
const listeners = new Map(), registrations = new Map(), pending = new Map();
const classes = new Map(), instances = new Map();
let sequence = 1, constructingPort = null;
const parseJSON = JSON.parse, stringifyJSON = JSON.stringify;
function browserError(name,message) {
    if (name === "TypeError") return new TypeError(message);
    if (name === "RangeError") return new RangeError(message);
    if (name === "SyntaxError") return new SyntaxError(message);
    if (name && name !== "Error") return makeDOMException(message, name);
    return new Error(message);
}
function call(op,args) {
    const r = parseJSON(native(op, stringifyJSON(args)));
    if ("error" in r) throw browserError(r.name,r.error);
    return r.value;
}
const features = call("features",[]);
if (features.channel) expose("DOMException", DOMException);
function install(target,name,value) {
    Object.defineProperty(target,name,{value,writable:true,configurable:true});
}
function getter(target,name,get) { Object.defineProperty(target,name,{get,configurable:true}); }
function expose(name,value) { install(root,name,value); }
function asyncCall(op,args,convert) {
    return new Promise((resolve,reject) => {
        const token = sequence++;
        pending.set(token,{resolve,reject,convert});
        try { call(op,[token,...args]); } catch(e) { pending.delete(token); reject(e); }
    });
}
const byObject = new WeakMap();
const collected = new FinalizationRegistry(id => {
    const entry = wrappers.get(id);
    if (entry && !entry.deref()) { wrappers.delete(id); call("release",[id]); }
});
function bind(obj,id) {
    wrappers.set(id,new WeakRef(obj)); byObject.set(obj,id);
    if (id !== 0) collected.register(obj,id);
    return obj;
}
function handle(obj) {
    if (!byObject.has(obj)) throw new TypeError("Illegal invocation");
    return byObject.get(obj);
}
function wrap(Type,id) {
    if (id === null) return null;
    const cached=wrappers.get(id);
    if (cached && cached.deref()) return cached.deref();
    return bind(Object.create(Type.prototype),id);
}
class BackgroundTarget {
    addEventListener(type,fn,options) { subscribe(this,String(type),fn,options,false); }
    removeEventListener(type,fn,options) {
        const capture=typeof options === "object" && options !== null ? !!options.capture : !!options;
        const list=registrations.get(this) || [];
        const old=list.find(r => !r.attr && r.type === String(type) && r.fn === fn && r.capture === capture);
        if (old) remove(old);
    }
}
function remove(r) {
    call("remove",[r.token]); listeners.delete(r.token);
    const list=registrations.get(r.target);
    if (list) { const i=list.indexOf(r); if(i>=0) list.splice(i,1); if(!list.length) registrations.delete(r.target); }
}
function subscribe(target,type,fn,options,attr) {
    const id=handle(target);
    const capture=options && typeof options === "object" ? !!options.capture : !!options;
    const once=!!(options && options.once);
    let list=registrations.get(target);
    if (!list) { list=[]; registrations.set(target,list); }
    const old=list.find(r => r.type === type && r.attr === attr && (attr || (r.fn===fn && r.capture===capture)));
    if (old) {
        if (!attr) return;
        if (typeof fn === "function") { old.fn=fn; return; }
        remove(old);
    }
    if (fn == null || (attr && typeof fn !== "function")) return;
    if (typeof fn !== "function" && typeof fn !== "object") throw new TypeError("Invalid event listener");
    const token=sequence++, record={target,type,fn,capture,once,attr,token};
    registrations.set(target,list);
    call("listen",[id,type,token,capture,once,attr]);
    listeners.set(token,record); list.push(record);
}
function attributes(target,names) {
    for (const type of names) Object.defineProperty(target,"on"+type,{
        configurable:true,get() { const r=(registrations.get(this)||[]).find(r => r.attr && r.type===type); return r ? r.fn : null; },
        set(fn) { subscribe(this,type,fn,false,true); }
    });
}
class Port extends BackgroundTarget {
    postMessage(data,options) { post(this,data,options); }
    start() { call("portStart",[handle(this)]); }
    close() { call("portClose",[handle(this)]); }
}
function port(id) {
    const p=wrap(Port,id); portIds.set(p,id); return p;
}
attributes(Port.prototype,["message","messageerror"]);
const clone = messageCodec(v => portIds.get(v),port);
const wire = webKitMessageCodec(v => portIds.get(v));
function post(target,data,options) {
    const transfer = Array.from(options && typeof options[Symbol.iterator] === "function" ? options : (options && options.transfer || []));
    const id=handle(target);
    const [bytes,ports]=wire.encode(data,transfer);
    const encoded = native.encodeBuffer(Uint8Array.from(bytes).buffer);
    const buffers = transfer.filter(item => portIds.get(item) === undefined);
    try { for (const buffer of buffers) native.finishTransfer(buffer,false); }
    catch (error) { throw browserError("DataCloneError","Invalid transferred buffer"); }
    call("postWire",[id,encoded,ports]);
    for (const buffer of buffers) native.finishTransfer(buffer,true);
}
if (features.channel) {
    expose("MessagePort",Port);
    expose("MessageChannel",class MessageChannel {
        constructor() { const ids=call("channel",[]); this.port1=port(ids[0]); this.port2=port(ids[1]); }
    });
}
if (features.worker) {
    class Worker extends BackgroundTarget {
        constructor(url,options) { super(); bind(this,call("worker",[String(url),options || {}])); }
        postMessage(data,options) { post(this,data,options); }
        terminate() { call("terminate",[handle(this)]); }
    }
    attributes(Worker.prototype,["message","messageerror","error"]); expose("Worker",Worker);
}
if (features.shared) {
    class SharedWorker extends BackgroundTarget {
        constructor(url,options) { super(); const ids=call("shared",[String(url),options || {}]); bind(this,ids[0]); this.port=port(ids[1]); }
    }
    attributes(SharedWorker.prototype,["error"]); expose("SharedWorker",SharedWorker);
}
const inWorker=features.dedicated || features.sharedScope || features.serviceScope;
if (inWorker) {
    bind(root,0); expose("self",root); expose("name",features.name); expose("location",Object.freeze({href:features.href}));
    expose("addEventListener",(type,fn,opts) => subscribe(root,String(type),fn,opts,false));
    expose("removeEventListener",(type,fn,opts) => BackgroundTarget.prototype.removeEventListener.call(root,type,fn,opts));
    attributes(root,["message","messageerror","error","connect","install","activate","fetch"]);
    if(features.dedicated) expose("postMessage",(data,options) => post(root,data,options));
    expose("importScripts",(...urls) => call("importScripts",urls.map(String)));
    if (!features.serviceScope) expose("close",() => call("closeWorker",[]));

}
class RemoteWorker extends BackgroundTarget {
    postMessage(data,options) { post(this,data,options); }
    get state() { return call("serviceState",[handle(this)]); }
}
attributes(RemoteWorker.prototype,["statechange"]);
class Registration extends BackgroundTarget {
    get installing() { return this.worker("installing"); }
    get waiting() { return this.worker("waiting"); }
    get active() { return this.worker("active"); }
    worker(key) { return wrap(RemoteWorker,call("registrationWorker",[handle(this),key])); }
    unregister() { return asyncCall("unregister",[handle(this)]); }
}
attributes(Registration.prototype,["updatefound"]);
function registration(r) { const obj=wrap(Registration,r[0]); obj.scope=r[1]; return obj; }
if (features.service) {
    class Container extends BackgroundTarget {
        register(url,options) { return asyncCall("registerService",[String(url),options || {}],registration); }
        get ready() { return asyncCall("serviceReady",[],registration); }
        get controller() { return wrap(RemoteWorker,call("controller",[])); }
    }
    attributes(Container.prototype,["message","messageerror","controllerchange"]);
    if (!root.navigator) expose("navigator",{});
    getter(root.navigator,"serviceWorker",() => wrap(Container,call("serviceContainer",[])));
}
if (features.serviceScope) {
    expose("skipWaiting",() => asyncCall("skipWaiting",[]));
    expose("clients",{claim:() => asyncCall("claim",[])});

}
function bodyValue(value) {
    if (features.blob && value instanceof root.Blob) return {kind:"blob",id:handle(value)};
    if (value instanceof ArrayBuffer || ArrayBuffer.isView(value))
        return {kind:"bytes",bytes:native.encodeBuffer(value)};
    return {kind:"text",text:String(value)};
}
if (features.url && !root.URL) {
    class URL {
        constructor(input,base) {
            const fields=call("url",base === undefined ? [String(input)] : [String(input),String(base)]);
            const keys=["href","origin","protocol","host","hostname","port","pathname","search","hash"];
            for (let i=0;i<keys.length;i++) this[keys[i]]=fields[i];
        }
        toString() { return this.href; }
        toJSON() { return this.href; }
    }
    expose("URL",URL);
}
let routeURLPattern;
if (features.urlPattern) {
    const components = ["protocol","username","password","hostname","port","pathname","search","hash"];
    const dictionaryKeys = ["baseURL","hash","hostname","password","pathname","port","protocol","search","username"];
    const metadata = new WeakMap();
    const toWellFormed = Function.prototype.call.bind(String.prototype.toWellFormed);
    function usvString(value) { return toWellFormed(`${value}`); }
    function isObject(value) {
        return value !== null && (typeof value === "object" || typeof value === "function");
    }
    function convertInput(value) {
        if (value != null && !isObject(value))
            return usvString(value);
        const init = Object.create(null);
        if (value != null) {
            for (const key of dictionaryKeys) {
                const member = value[key];
                if (member !== undefined) init[key] = usvString(member);
            }
        }
        return init;
    }
    routeURLPattern = value => metadata.has(value) ? metadata.get(value)[0] : convertInput(value);
    function attributesOf(value) {
        const attributes = metadata.get(value);
        if (!attributes) throw new TypeError("Illegal URLPattern invocation");
        return attributes;
    }
    function runPattern(value,input,baseURL,exec) {
        const id = attributesOf(value)[0];
        const converted = convertInput(input);
        const base = baseURL === undefined ? null : usvString(baseURL);
        const matches = call(exec ? "urlPatternExec" : "urlPatternTest",[id,converted,base]);
        if (!exec || matches === null) return matches;
        const inputs = [typeof converted === "string" ? converted : {...converted}];
        if (base !== null) inputs.push(base);
        const result = {inputs};
        for (let i=0; i<components.length; i++) {
            const [input, entries] = matches[i];
            const groups = {};
            for (const [key, group] of entries) {
                Object.defineProperty(groups,key,{value:group === null ? undefined : group,
                    writable:true,enumerable:true,configurable:true});
            }
            result[components[i]] = {input,groups};
        }
        return result;
    }
    class URLPattern {
        constructor(input=undefined,baseOrOptions=undefined,options=undefined) {
            const converted = convertInput(input);
            const takesBase = arguments.length >= 3 || (baseOrOptions != null && !isObject(baseOrOptions));
            const base = takesBase ? usvString(baseOrOptions) : null;
            const opts = takesBase ? options : baseOrOptions;
            if (opts != null && !isObject(opts)) throw new TypeError("Invalid URLPatternOptions");
            const attributes = call("urlPattern",[opts != null && !!opts.ignoreCase,converted,base]);
            bind(this,attributes[0]);
            metadata.set(this,attributes);
        }
        test(input=undefined,baseURL=undefined) { return runPattern(this,input,baseURL,false); }
        exec(input=undefined,baseURL=undefined) { return runPattern(this,input,baseURL,true); }
    }
    for (const [index, name] of [...components,"hasRegExpGroups"].entries()) {
        Object.defineProperty(URLPattern.prototype,name,{get() { return attributesOf(this)[index+1]; },
            configurable:true,enumerable:true});
    }
    for (const name of ["test","exec"])
        Object.defineProperty(URLPattern.prototype,name,{enumerable:true});
    Object.defineProperty(URLPattern.prototype,Symbol.toStringTag,{value:"URLPattern",configurable:true});
    expose("URLPattern",URLPattern);
}
if (features.blob) {
    expose("Blob",class Blob {
        constructor(parts=[],options={}) {
            const info=call("blob",[Array.from(parts,bodyValue),options]);
            bind(this,info[0]); this.size=info[1]; this.type=info[2];
        }
        text() { return asyncCall("body",[handle(this),"blob","text"]); }
        arrayBuffer() { return asyncCall("body",[handle(this),"blob","bytes"],bodyBuffer); }
    });
}
if (features.objectURL) {
    install(root.URL,"createObjectURL",blob => call("blobURL",[handle(blob)]));
    install(root.URL,"revokeObjectURL",url => call("revokeURL",[String(url)]));
}
function byteString(value) {
    const text = String(value);
    for (let i=0; i<text.length; i++)
        if (text.charCodeAt(i)>255) throw new TypeError("Invalid HTTP header byte");
    return text;
}
function headerPairs(init) {
    if (init === undefined) return [];
    if (init === null) throw new TypeError("Invalid headers");
    if (typeof init[Symbol.iterator] === "function")
        return Array.from(init, pair => Array.from(pair, byteString));
    return Object.keys(init).map(key => [byteString(key), byteString(init[key])]);
}
class Headers {
    constructor(init) { bind(this,call("headers",[headerPairs(init)])); }
    get(name) { return call("header",[handle(this),"get",byteString(name)]); }
    has(name) { return this.get(name) !== null; }
    set(name,value) { call("header",[handle(this),"set",byteString(name),byteString(value)]); }
    append(name,value) { call("header",[handle(this),"append",byteString(name),byteString(value)]); }
    delete(name) { call("header",[handle(this),"delete",byteString(name)]); }
    getSetCookie() { return call("header",[handle(this),"getSetCookie"]); }
    *entries() {
        const cursor=wrap(Object,call("header",[handle(this),"iterator"]));
        try {
            let pair;
            while ((pair=call("headerNext",[handle(cursor)])) !== null) yield pair;
        } finally {
            call("release",[handle(cursor)]);
        }
    }
    *keys() { for (const pair of this.entries()) yield pair[0]; }
    *values() { for (const pair of this.entries()) yield pair[1]; }
    [Symbol.iterator]() { return this.entries(); }
    forEach(fn,receiver) { for (const [key,value] of this) fn.call(receiver,value,key,this); }
}
function responseInfo(obj,info) {
    obj.status=info[1]; obj.statusText=info[2]; obj.url=info[3]; obj.type=info[4]; obj.redirected=info[5]; obj.headers=wrap(Headers,info[6]);
    return obj;
}
function bodyBuffer(value) { return native.decodeBuffer(value); }
function response(info) { return responseInfo(wrap(root.Response,info[0]),info); }
const requestHandles = new WeakMap();
const signalState = new WeakMap(), responseSignals = new WeakMap();
function withAbortReason(promise,signal) {
    if (!signal) return promise;
    return promise.catch(error => {
        if (signal.aborted && error && error.name === "AbortError") throw signal.reason;
        throw error;
    });
}
if (features.fetch) {
    expose("Headers",Headers);
    const signalKey={};
    class AbortSignal extends BackgroundTarget {
        constructor(key) {
            super();
            if(key !== signalKey) throw new TypeError("Illegal constructor");
            bind(this,call("newAbortSignal",[]));
            signalState.set(this,{aborted:false,reason:undefined});
        }
        get aborted() { return signalState.get(this).aborted; }
        get reason() { return signalState.get(this).reason; }
        throwIfAborted() { if(this.aborted) throw this.reason; }
        static abort(reason) { const c=new AbortController(); c.abort(reason); return c.signal; }
    }
    attributes(AbortSignal.prototype,["abort"]);
    const controllerSignals=new WeakMap();
    class AbortController {
        constructor() { controllerSignals.set(this,new AbortSignal(signalKey)); }
        get signal() { return controllerSignals.get(this); }
        abort(reason) {
            const signal=this.signal, state=signalState.get(signal);
            if(state.aborted) return;
            if(reason===undefined) { reason=new Error("The operation was aborted"); reason.name="AbortError"; }
            state.aborted=true; state.reason=reason;
            call("abort",[handle(signal)]);
        }
    }
    expose("AbortSignal",AbortSignal); expose("AbortController",AbortController);
    expose("Response",class Response {
        constructor(body=null,init={}) {
            const options=Object.assign({},init);
            if (options.headers !== undefined) options.headers=headerPairs(options.headers);
            const info=call("response",[body === null ? null : bodyValue(body),options]);
            bind(this,info[0]); responseInfo(this,info);
        }
        get ok() { return this.status >= 200 && this.status <= 299; }
        get bodyUsed() { return call("bodyUsed",[handle(this)]); }
        text() { return withAbortReason(asyncCall("body",[handle(this),"response","text"]),responseSignals.get(this)); }
        json() { return this.text().then(parseJSON); }
        arrayBuffer() { return withAbortReason(asyncCall("body",[handle(this),"response","bytes"],bodyBuffer),responseSignals.get(this)); }
        clone() { const copy=response(call("cloneResponse",[handle(this)])); responseSignals.set(copy,responseSignals.get(this)); return copy; }
    });
    expose("fetch",async (input,init={}) => {
        const opts=Object.assign({},init);
        if(opts.body != null) opts.body=bodyValue(opts.body);
        if(opts.headers !== undefined) opts.headers=headerPairs(opts.headers);
        const resource=requestHandles.has(input) ? {request:requestHandles.get(input)} : String(input);
        const signal=opts.signal;
        if(signal != null) {
            if(!signalState.has(signal)) return Promise.reject(new TypeError("Expected an AbortSignal"));
            if(signal.aborted) return Promise.reject(signal.reason);
            opts.signal=handle(signal);
        }
        return withAbortReason(asyncCall("fetch",[resource,opts],info=>{
            const result=response(info); responseSignals.set(result,signal); return result;
        }),signal);
    });
}
class Worklet { addModule(url,opts) { return asyncCall("addModule",[handle(this),String(url),opts || {}]); } }
if (features.paint) {
    if (!root.CSS) expose("CSS",{});
    getter(root.CSS,"paintWorklet",() => wrap(Worklet,call("paintWorklet",[])));
}
if (features.audio || features.offline) {
    class Context extends BackgroundTarget {
        constructor(op,args) {
            super(); const info=call(op,args); bind(this,info[0]); this.audioWorklet=info[1] === null ? undefined : wrap(Worklet,info[1]);
            this.destination=wrap(BackgroundTarget,info[2]); this.sampleRate=info[3];
        }
    }
    if(features.audio) expose("AudioContext",class AudioContext extends Context {
        constructor(...args) { super("audio",args); }
        resume() { return asyncCall("resume",[handle(this)]); }
        close() { return asyncCall("closeAudio",[handle(this)]); }
    });
    if(features.offline) expose("OfflineAudioContext",class OfflineAudioContext extends Context {
        constructor(...args) { super("offline",args); }
        startRendering() { return asyncCall("render",[handle(this)],info => {
            const channels=info[1].map(s=>new Float32Array(native.decodeBuffer(s)));
            return {sampleRate:info[0],length:channels[0].length,numberOfChannels:channels.length,getChannelData:i=>channels[i]};
        }); }
    });
    if(features.audioNode) {
        class AudioWorkletNode extends BackgroundTarget {
            constructor(context,name,opts={}) {
                super();
                const options=Object.assign({},opts);
                delete options.processorOptions;
                const [bytes]=wire.encode(opts.processorOptions,[]);
                const ids=call("audioNode",[handle(context),String(name),options,native.encodeBuffer(Uint8Array.from(bytes).buffer)]);
                bind(this,ids[0]); this.port=port(ids[1]);
            }
            connect(dest,output=0,input=0) { call("connect",[handle(this),handle(dest),output,input]);return dest; }
            disconnect() { call("disconnect",[handle(this)]); }
        }
        attributes(AudioWorkletNode.prototype,["processorerror"]);expose("AudioWorkletNode",AudioWorkletNode);
    }
}
if(features.processor) {
    expose("AudioWorkletProcessor",class AudioWorkletProcessor {
        constructor() { if (!constructingPort) throw new TypeError("Illegal constructor"); this.port=constructingPort; constructingPort=null; }
    });
    for(const [i,key] of ["sampleRate","currentFrame","currentTime"].entries()) getter(root,key,()=>call("clock",[])[i]);
    expose("registerProcessor",(name,ctor) => {
        if(typeof ctor !== "function" || typeof ctor.prototype.process !== "function") throw new TypeError("Invalid processor");
        name=String(name); call("processor",[name,ctor.parameterDescriptors || []]); classes.set(name,ctor);
    });
}
if(features.painter) expose("registerPaint",(name,ctor) => {
    if(typeof ctor !== "function" || typeof ctor.prototype.paint !== "function") throw new TypeError("Invalid paint class");
    name=String(name); call("painter",[name,ctor.inputProperties || [],ctor.inputArguments || [],ctor.contextOptions || {}]); classes.set(name,ctor);
});
const installEventIDs = new WeakMap();
function routeDictionary(value) {
    if (value == null) return {};
    if (typeof value !== "object" && typeof value !== "function") throw new TypeError("Expected a route dictionary");
    return value;
}
function routeSequence(value, iterator, convert) {
    if (typeof iterator !== "function") throw new TypeError("Expected an iterable route sequence");
    const items = [];
    for (const item of { [Symbol.iterator]() { return iterator.call(value); } })
        items.push(convert(item));
    return items;
}
function convertRouteCondition(value,depth) {
    if (!depth) throw new TypeError("Router registration limit is hit");
    const dict = routeDictionary(value), result = Object.create(null);
    const not = dict.not;
    if (not !== undefined) result.not = convertRouteCondition(not,depth-1);
    const or = dict.or;
    if (or !== undefined) result.or = routeSequence(or,or[Symbol.iterator],item => convertRouteCondition(item,depth-1));
    for (const key of ["requestDestination","requestMethod","requestMode","runningStatus"]) {
        const member = dict[key];
        if (member !== undefined) result[key] = key === "requestMethod" ? byteString(`${member}`) : `${member}`;
    }
    const pattern = dict.urlPattern;
    if (pattern !== undefined) result.urlPattern = routeURLPattern(pattern);
    return result;
}
function convertRouteRule(value) {
    const rule = routeDictionary(value);
    const raw = rule.condition;
    if (raw === undefined) throw new TypeError("Route condition is required");
    const condition = convertRouteCondition(raw,10);
    const source = rule.source;
    if (source === undefined) throw new TypeError("Route source is required");
    if (source === null || typeof source === "object" || typeof source === "function") {
        const cacheName = source == null ? undefined : source.cacheName;
        return {condition,source:cacheName === undefined ? {} : {cacheName:`${cacheName}`}};
    }
    return {condition,source:`${source}`};
}
async function addRoutes(value) {
    const eventId = installEventIDs.get(this);
    if (eventId === undefined) throw new TypeError("Illegal InstallEvent invocation");
    const rule = routeDictionary(value);
    const iterator = rule[Symbol.iterator];
    const rules = iterator == null ? [convertRouteRule(rule)] : routeSequence(rule,iterator,convertRouteRule);
    await asyncCall("addRoutes",[eventId,rules]);
}
function extend(id,promise,response) {
    const token=sequence++; call("extend",[id,token,response]);
    Promise.resolve(promise).then(value => {
        if (response && !(value instanceof root.Response)) throw new TypeError("Expected Response");
        return call("settleExtension",[token,true,response ? handle(value) : null]);
    }).catch(error => call("settleExtension",[token,false,String(error)]));
}
function deliver(op,a) {
    if(op === "resolved" || op === "rejected") {
        const p=pending.get(a[0]); if(!p) return;pending.delete(a[0]);
        if(op === "rejected") p.reject(browserError(a[1],a[2]));
        else { try { p.resolve(p.convert ? p.convert(a[1]) : a[1]); } catch(e) { p.reject(e); } }
    } else if(op === "event") {
        const r=listeners.get(a[0]); if(!r) return;
        if(r.once) remove(r);
        const e=a[1]; e.target=r.target; e.currentTarget=r.target; e.ports=e.ports.map(port);
        if(e.wireBytes) {
            try { e.data=wire.decode(new Uint8Array(native.decodeBuffer(e.wireBytes)),e.ports,[]); }
            catch(error) { return {decodeError:true}; }
        } else if(e.data) e.data=clone.decode(e.data);
        if(e.sourcePort) e.source=port(e.sourcePort);
        else if(e.source) e.source=wrap(RemoteWorker,e.source);
        if(e.request) {
            const [id,url,method,headers]=e.request;
            e.request=wrap(Object,id); e.request.url=url; e.request.method=method; e.request.headers=wrap(Headers,headers); requestHandles.set(e.request,id);
        }
        if(e.installEvent) {
            installEventIDs.set(e,e.extension);
            e.addRoutes = addRoutes;
        }
        if(e.extension) { e.waitUntil=p=>extend(e.extension,p,false); if(e.type==="fetch") e.respondWith=p=>extend(e.extension,p,true); }
        if(typeof r.fn==="function") r.fn.call(r.target,e); else r.fn.handleEvent(e);
    } else if(op === "newProcessor") {
        const ctor=classes.get(a[0]), id=sequence++;
        constructingPort=port(a[1]);
        try {
            const options=wire.decode(new Uint8Array(native.decodeBuffer(a[2])),[],[]);
            instances.set(id,new ctor({processorOptions:options}));
        } finally { constructingPort=null; }
        return id;
    } else if(op === "renderQuantum") {
        const decode=s=>new Float32Array(native.decodeBuffer(s));
        const inputs=a[1].map(bus=>bus.map(decode));
        const outputs=a[2].map(bus=>bus.map(n=>new Float32Array(n)));
        const parameters={};
        for(const [key,data] of a[3]) Object.defineProperty(parameters,key,{value:decode(data),enumerable:true});
        const active=instances.get(a[0]).process(inputs,outputs,parameters);
        return [!!active,outputs.map(bus=>bus.map(channel=>native.encodeBuffer(channel.buffer)))];
    } else if(op === "retire") {
        instances.delete(a[0]);
    } else if(op === "paintOnce") {
        const commands=[],ctx={};
        for(const op of ["fillRect","strokeRect","clearRect","beginPath","moveTo","lineTo","closePath","stroke","fill","save","restore"])
            ctx[op]=(...args)=>commands.push([op,...args]);
        for(const op of ["fillStyle","strokeStyle","lineWidth"]) Object.defineProperty(ctx,op,{set(v){commands.push([op,v]);}});
        const painter = new (classes.get(a[0]))();
        painter.paint(ctx,a[1],new Map(a[2]),a[3]); return commands;
    }
}
function dispatch(op,text) {
    try { return stringifyJSON({value:deliver(op,parseJSON(text))}); }
    catch(e) { return stringifyJSON({error:String(e && e.message || e)}); }
}
Object.defineProperty(dispatch, "createDOMException", {value:makeDOMException});
return dispatch;

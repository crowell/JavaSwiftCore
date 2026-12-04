function verify(value, message) { if (!value) throw new Error(message); }
function message(target) { return new Promise((resolve,reject) => {
    target.onmessage=e=>resolve(e.data); target.onmessageerror=()=>reject(new Error("Message could not be cloned"));
    target.onerror=e=>reject(new Error(e.message || "Worker error"));
}); }
async function classic() {
    const w=new Worker("./classic.js");
    try {
        const untouched = new ArrayBuffer(4);
        let refused = false;
        try { w.postMessage(null,[untouched,untouched]); } catch (e) { refused = e.name === "DataCloneError"; }
        verify(refused && untouched.byteLength === 4,"failed transfer changed the sender");
        for(let i=1;i<=2;i++) {
            const ch=new MessageChannel(), received=message(ch.port1);
            const payload={bytes:new Uint8Array([18,24])}; payload.self=payload;
            w.postMessage(payload,[ch.port2,payload.bytes.buffer]);
            verify(payload.bytes.byteLength===0,"transfer did not detach the sender");
            const data=await received;
            verify(data.identity===expected && data.count===i && data.sum===42 && data.cycle,"incorrect worker reply "+JSON.stringify(data));
            ch.port1.close();
        }
    } finally { w.terminate(); }
}
async function blob() {
    const source = `onmessage = async e => {
        const reply = await fetch(e.data);
        postMessage([globalThis.__javaSwiftCoreTestRealm === true ? "JavaSwiftCore" : "JavaScriptCore", (await reply.json()).value]);
    };`;
    const url = URL.createObjectURL(new Blob([source], {type:"text/javascript"}));
    const w = new Worker(url);
    try {
        const received = message(w);
        w.postMessage(new URL("data.json",baseURL).href);
        const data = await received;
        verify(data[0]===expected && data[1]===42,"incorrect blob worker or fetch response");
    } finally { w.terminate(); URL.revokeObjectURL(url); }
}
async function policy() {
    let blocked = false;
    try {
        const w = new Worker("./blocked.js");
        blocked = await new Promise(resolve => { w.onerror=()=>resolve(true); w.onmessage=()=>resolve(false); });
        w.terminate();
    } catch (e) { blocked = e.name === "SecurityError"; }
    verify(blocked,"worker-src allowed the blocked worker");
}
async function modules() {
    const w=new Worker("./module.mjs",{type:"module"});
    try {
        const data=await message(w);
        verify(data.identity===expected && data.count===42 && data.isolated,"incorrect module reply "+JSON.stringify(data));
    } finally { w.terminate(); }
}
async function nested() {
    const worker=new Worker("./nested.js");
    try {
        const result=await message(worker);
        verify(result[0]===expected && result[1].identity===expected && result[1].count===42,"incorrect nested worker reply");
    } finally { worker.terminate(); }
}
async function shared() {
    const module=which==="shared-module", url=module ? "./shared.mjs" : "./shared.js";
    const options=module ? {name:"background-module",type:"module"} : "background-test";
    const a=new SharedWorker(url,options), reply=message(a.port);
    a.port.postMessage(40);
    const first=await reply;
    const b=new SharedWorker(url,options), next=message(b.port);
    b.port.postMessage(41);
    const second=await next;
    verify(first[0]===expected && first[1]===1 && second[0]===expected && second[1]===2 && second[2]===42,"incorrect shared worker replies "+JSON.stringify([first,second]));
    a.port.close(); b.port.close();
}
async function service() {
    const reg=await (which==="service-module" ? navigator.serviceWorker.register("./service.mjs",{type:"module"}) : navigator.serviceWorker.register("./service.js"));
    try {
        const ready=await navigator.serviceWorker.ready;
        const ports=new MessageChannel(), reply=message(ports.port1);
        ready.active.postMessage(41,[ports.port2]);
        const data=await reply;
        verify(data[0]===expected && data[1]===42,"incorrect service worker reply "+JSON.stringify(data));
        ports.port1.close();
        if (!navigator.serviceWorker.controller)
            await new Promise(resolve => { navigator.serviceWorker.oncontrollerchange=resolve; });
        const interception=await fetch("./intercept");
        verify(await interception.text()===expected,"incorrect service worker fetch response");
    } finally { await reg.unregister(); }
}
async function audio() {
    const ctx=new OfflineAudioContext(1,128,48000);
    await ctx.audioWorklet.addModule("./audio.mjs");
    const node=new AudioWorkletNode(ctx,"swift-meter",{processorOptions:{signal:0.375}});
    const result=message(node.port);
    node.connect(ctx.destination);
    const buffer=await ctx.startRendering();
    verify(buffer.getChannelData(0)[32]===0.375,"incorrect audio output");
    verify((await result)===expected,"incorrect audio callback engine");
    node.disconnect();
}
async function paint() {
    if (expected === "JavaSwiftCore") {
        let denied = false;
        try { await CSS.paintWorklet.addModule("./wrong-mime.txt"); } catch (e) { denied = true; }
        verify(denied,"paint worklet accepted the wrong MIME type");
        denied = false;
        try { await CSS.paintWorklet.addModule(baseURL.replace("127.0.0.1","localhost") + "paint.mjs"); } catch (e) { denied = true; }
        verify(denied,"paint worklet accepted a cross-origin module without CORS");
        await CSS.paintWorklet.addModule("./paint.mjs");
    } else {
        // This pinned WebKit's experimental JSC path accepts source text.
        await CSS.paintWorklet.addModule(legacyPaintSource);
    }
    // Keep the document onscreen until WebKit has painted the registered tile.
    await new Promise(resolve => setTimeout(resolve,1500));
}
const checks={classic,blob,modules,nested,shared,"shared-module":shared,service,"service-module":service,audio,paint,policy};
try {
    await checks[which]();
    document.getElementById("pass").click();
} catch(e) {
    document.getElementById("fail").click();
    throw e;
}

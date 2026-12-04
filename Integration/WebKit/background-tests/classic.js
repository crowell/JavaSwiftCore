importScripts("helper.js");
let calls = 0;
onmessage = ({data, ports}) => {
    calls++;
    const reply = {identity: engine(), count:calls, sum:data.bytes[0] + data.bytes[1], cycle:data === data.self};
    globalThis.respond = () => ports[0].postMessage(reply);
    setTimeout("respond()",0);
};

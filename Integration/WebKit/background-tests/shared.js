importScripts("helper.js");
let connections = 0;
onconnect = e => {
    connections++;
    const port = e.ports[0];
    port.onmessage = m => port.postMessage([engine(),connections,m.data+1]);
};

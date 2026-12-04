import { identity } from "./extra.mjs";
let connections = 0;
onconnect = e => {
    const port = e.ports[0], count = ++connections;
    port.onmessage = e => port.postMessage([identity(), count, e.data + 1]);
};

importScripts("helper.js");
const child = new Worker("./module.mjs", {type:"module"});
child.onerror = () => postMessage(["error"]);
child.onmessage = e => {
    postMessage([engine(), e.data]);
    child.terminate();
};

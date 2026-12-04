import { identity } from "./extra.mjs";
class Meter extends AudioWorkletProcessor {
    constructor(options) { super(); this.signal=options.processorOptions.signal; this.announced=false; }
    process(inputs,outputs) {
        if(!this.announced) { this.port.postMessage(identity()); this.announced=true; }
        outputs[0][0].fill(this.signal);
        return true;
    }
}
registerProcessor("swift-meter",Meter);

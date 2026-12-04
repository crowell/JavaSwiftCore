// Only used when an existing JavaScriptCore world sends a WebCore event
// whose data is already a JavaScriptCore value.
const codec = messageCodec(portID, () => { throw new TypeError("Unexpected port decode"); });
return event => JSON.stringify(codec.encode(event.data));
